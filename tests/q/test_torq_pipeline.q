// test_torq_pipeline.q - the TorQ adapter's startup assertions (.qt.qtorq.pipeline).
//
// scripts/processes/torq_pipeline.q is the ONE place a pipeline meets TorQ,
// and most of it cannot be exercised without a live stack: it opens
// handles, subscribes and installs timers. `assert_publishable` can, and is
// the piece worth holding, because the failure it guards is the one that
// leaves no trace anywhere.
//
// A tickerplant handed `.u.upd` for a table it does not define discards the
// rows. It does not throw, the publisher logs nothing, and the plant logs
// nothing - so a service can publish a correct answer onto a table that
// does not exist for as long as anyone leaves it running. fxpositions1 did
// exactly that, every five seconds, until #287.
//
// The handle is a FUNCTION here. `assert_publishable` uses it as `h"tables[]"`,
// which is how a q IPC handle is called, so a lambda taking that string
// stands in for a whole tickerplant.

// torq_pipeline.q is loaded by run_tests.q itself, alongside src/init.q -
// .qtorq is part of what the whole suite runs against, not something this
// file has to bring in.


/ A stand-in tickerplant that defines exactly these tables.
.qt.qtorq.pipeline.plant:{[known] {[known;query] $[query~"tables[]"; known; '"unexpected query: ",query]}[known]}

.qt.qtorq.pipeline.test_a_declared_table_the_plant_defines_is_accepted:{[t]
    h:.qt.qtorq.pipeline.plant[`trades`quote`fx_position];
    .qunit.assertEquals[.qtorq.assert_publishable[h;`fx_position`quote];
        `fx_position`quote;
        "the declared tables are handed back unchanged, so the call can sit in a chain"]};

/ A job that publishes ONE table declares it as an atom, and `except` takes
/ a list on the left - so the unnormalised form was a 'type, and every feed
/ plus posbook would have failed to start on an assertion written to
/ protect them. Caught by this test before it reached a process.
.qt.qtorq.pipeline.test_one_declared_table_is_an_atom_not_a_one_element_list:{[t]
    h:.qt.qtorq.pipeline.plant[`trades`quote`fx_position];
    .qunit.assertEquals[.qtorq.assert_publishable[h;`fx_position];
        `fx_position;
        "an atom is accepted and handed back as it came"]};

.qt.qtorq.pipeline.test_every_declared_table_is_checked_not_just_the_first:{[t]
    h:.qt.qtorq.pipeline.plant[`trades`quote`fx_position];
    .qunit.assertThrows[{.qtorq.assert_publishable[x;`fx_position`fx_limit_breach]};h;
        "*fx_limit_breach*";
        "the second of two declared tables is missing and must be named"]};

.qt.qtorq.pipeline.test_the_refusal_names_every_missing_table_not_only_one:{[t]
    h:.qt.qtorq.pipeline.plant[`trades`quote];
    .qunit.assertThrows[{.qtorq.assert_publishable[x;`fx_position`fx_limit_breach]};h;
        "*fx_position, fx_limit_breach*";
        "both missing tables are listed, so one restart fixes both"]};

/ The regression, stated as itself: fxpositions1's two tables against a
/ plant carrying the nineteen a generated database.q used to define.
.qt.qtorq.pipeline.test_the_fx_positions_pair_against_a_plant_that_forgot_them:{[t]
    h:.qt.qtorq.pipeline.plant[`crypto_book`crypto_trades`executions`mkt_orderbook`orders`position`quote`quotes`trade`trades`wide_orderbook];
    .qunit.assertThrows[{.qtorq.assert_publishable[x;`fx_position`fx_limit_breach]};h;
        "*discarded without an error*";
        "the message says what happens to the rows, not just that a table is absent"]};

/ A feed that publishes nothing must not be made to ask the plant anything:
/ cross1 declares no publishes, and a round trip for an empty list would be
/ a query per process start for no answer.
.qt.qtorq.pipeline.test_a_job_that_publishes_nothing_asks_the_plant_nothing:{[t]
    h:{[query] '"the plant must not be queried for an empty publish list"};
    .qunit.assertEquals[.qtorq.assert_publishable[h;`symbol$()];
        `symbol$();
        "no publishes means no round trip"]};

/ A subscription to a table the plant lacks is refused naming the job, the
/ table and what to do, not left to q's bare undefined-name error (#2933).
.qt.qtorq.pipeline.test_a_subscription_to_a_table_the_plant_lacks_names_the_job_and_the_fix:{[t]
    h:.qt.qtorq.pipeline.plant[`trades`quote];
    .qunit.assertThrows[{.qtorq.assert_subscribable[`job_a;x;`quote`tbl_typo]};h;
        "qtorq.assert_subscribable: job_a subscribes to tbl_typo, which the tickerplant does not define*";
        "the job and the missing table are in the message"];
    .qunit.assertThrows[{.qtorq.assert_subscribable[`job_a;x;`tbl_typo]};h;
        "*add the table to src/etl/plant_tables.q and restart the stack";
        "and so is the remedy"];
    .qunit.assertEquals[.qtorq.assert_subscribable[`job_a;h;`quote`trades];`quote`trades;
        "tables the plant defines pass and are handed back"]};

/ --- the handlers the plant calls on a period boundary -------------------

/ These exist because every uqf process was throwing `'endofperiod` once a
/ period into its own stderr log, where nothing looks (#298). What makes
/ them worth a test is that the FIRST version defined them under the wrong
/ names - `.endofperiod` rather than root `endofperiod` - which is
/ resolvable, greppable, and never called by anything. Asserting the root
/ name is the only thing that separates the two.
.qt.qtorq.pipeline.test_the_period_handlers_land_at_root_where_the_plant_calls_them:{[t]
    .qtorq.install_period_handlers[];
    .qunit.assertEquals[type @[get;`endofperiod;`missing];100h;
        "the plant sends (`endofperiod;x;y;z) to a ROOT name, like upd"];
    .qunit.assertEquals[type @[get;`endofday;`missing];100h;
        "and (`endofday;x;y) to another"]};

.qt.qtorq.pipeline.test_the_period_handlers_take_what_the_plant_sends:{[t]
    .qtorq.install_period_handlers[];
    / .stpps.endp sends three arguments and .stpps.end two; a handler of
    / the wrong arity throws exactly like a missing one, and into the same
    / log nobody reads.
    .qunit.assertEquals[count (value get `endofperiod)1;3;
        "endofperiod takes currentperiod, nextperiod and data"];
    .qunit.assertEquals[count (value get `endofday)1;2;
        "endofday takes the date and data"]};

.qt.qtorq.pipeline.test_installing_them_reports_what_it_defined:{[t]
    .qunit.assertEquals[.qtorq.install_period_handlers[];`endofperiod`endofday;
        "so a caller can see which names were claimed at root"]};

/ --- the bookkeeping the adapter does on every batch -----------------------

/ These need no tickerplant, which is the point: they sat uncovered next to
/ three .qtorq entries that genuinely do need one (#462), and the tempting
/ fix was to write all of them into coverage_baseline.txt together. That list
/ means "nothing covers this ON PURPOSE", so putting a pure millisecond
/ conversion into it would have been a lie that got harder to notice every
/ time someone read past it.

.qt.qtorq.pipeline.test_elapsed_ms_is_milliseconds_not_nanoseconds_or_seconds:{[t]
    / The unit is the only thing here that can be wrong, and it is wrong
    / silently: every log line this feeds carries a plausible number either
    / way. A lower bound with a generous ceiling rather than an equality -
    / .z.p advances between building t0 and reading it, so an exact match
    / would be a flake waiting for a slow machine. 2000 <= x < 10000 admits
    / neither 2 (seconds) nor 2000000000 (nanoseconds).
    ms:.qtorq.elapsed_ms .z.p-0D00:00:02;
    .qunit.assertEquals[type ms;-7h;"a long, which is what the log fields take"];
    .qunit.assertTrue[(ms>=2000) and ms<10000;
        "two seconds ago reads as ~2000 ms"]};

.qt.qtorq.pipeline.test_record_received_counts_a_table_batch_by_its_rows:{[t]
    saved:.qtorq.received;
    `.qtorq.received set (`symbol$())!`long$();
    n1:.qtorq.record_received[`trades;([] sym:`EURUSD`GBPUSD)];
    n2:.qtorq.record_received[`trades;([] sym:enlist `EURUSD)];
    total:.qtorq.received `trades;
    `.qtorq.received set saved;
    .qunit.assertEquals[(n1;n2);(2;1);"each call returns its OWN batch's rows, not the total"];
    .qunit.assertEquals[total;3;"and the counter accumulates across batches"]};

.qt.qtorq.pipeline.test_record_received_counts_the_columns_form_by_its_first_column:{[t]
    / A batch is a table (98h) or a list of column vectors, and the second is
    / what a feed sends. Counting that with `count x` gives the number of
    / COLUMNS - a small plausible number, wrong on every batch, and wrong in
    / a direction nothing downstream would notice.
    saved:.qtorq.received;
    `.qtorq.received set (`symbol$())!`long$();
    n:.qtorq.record_received[`quote;(`EURUSD`GBPUSD`USDJPY;1.1 1.2 150.0;1.2 1.3 150.1)];
    `.qtorq.received set saved;
    .qunit.assertEquals[n;3;"three columns of three rows is three rows, not three columns"]};

.qt.qtorq.pipeline.test_record_received_starts_a_table_at_zero_not_at_null:{[t]
    / `0^received t` on a table never seen before. The typed empty dictionary
    / that relies on is the one the coverage tool corrupted in #460, which is
    / how that bug reached q-unit at all - see test_coverage_tool.q.
    saved:.qtorq.received;
    `.qtorq.received set (`symbol$())!`long$();
    n:.qtorq.record_received[`never_seen_before;([] a:enlist 1)];
    total:.qtorq.received `never_seen_before;
    `.qtorq.received set saved;
    .qunit.assertEquals[(n;total);(1;1);"the first batch counts as one, not as null"]};

/ Run .qtorq.apply_log_flags on a start line's parsed flags, from both
/ switches off, and return what it left them as - then put them back: they
/ are process globals, and a suite that left DEBUG on would change what every
/ later suite prints.
/ @param opts a parsed command line, as .Q.opt returns it
/ @return (debug_enabled;trace_enabled) as the flags left them
.qt.qtorq.pipeline.log_flags_after:{[opts]
    saved:(.qetl.log.debug_enabled;.qetl.log.trace_enabled;.qetl.log.queries_enabled);
    .qetl.log.debug 0b; .qetl.log.trace 0b; .qetl.log.queries 0b;
    .qtorq.apply_log_flags opts;
    after:(.qetl.log.debug_enabled;.qetl.log.trace_enabled);
    .qetl.log.debug saved 0; .qetl.log.trace saved 1; .qetl.log.queries saved 2;
    after};

.qt.qtorq.pipeline.test_apply_log_flags_turns_trace_and_debug_on_for_trace:{[t]
    / `uqs start --trace` puts -trace on the start line (#2675). It must be on
    / before the first source request, and it brings DEBUG with it, as
    / torq_backfill.q's -trace does.
    .qunit.assertEquals[.qt.qtorq.pipeline.log_flags_after (enlist`trace)!enlist ();11b;
        "-trace switches TRACE on, and DEBUG with it"]};

.qt.qtorq.pipeline.test_apply_log_flags_leaves_trace_off_without_the_flag:{[t]
    .qunit.assertEquals[.qt.qtorq.pipeline.log_flags_after (`symbol$())!();00b;
        "no flag: both stay off"];
    .qunit.assertEquals[.qt.qtorq.pipeline.log_flags_after (enlist`verbose)!enlist ();10b;
        "-verbose is DEBUG alone"]};

.qt.qtorq.pipeline.test_apply_log_flags_leaves_the_settings_as_it_found_them:{[t]
    saved:(.qetl.log.debug_enabled;.qetl.log.trace_enabled);
    .qt.qtorq.pipeline.log_flags_after (enlist`trace)!enlist ();
    .qunit.assertEquals[(.qetl.log.debug_enabled;.qetl.log.trace_enabled);saved;
        "this suite's helper puts both switches back"]};

/ --- reload reporting and the outbound credential (backfill -> HDB) ----

/ A stand-in HDB handle: records each message it is sent.
.qt.qtorq.pipeline.reload_seen:();
.qt.qtorq.pipeline.hdb_ok:{[msg] .qt.qtorq.pipeline.reload_seen,:enlist msg; ::};
.qt.qtorq.pipeline.hdb_broken:{[msg] '"reload exploded"};

/ The case that logged `hdbs=0` before: two HDBs registered, neither handle
/ opened (refused with `access`). Nothing reloads, and it is now an ERROR, not
/ an INFO indistinguishable from "no HDB running".
.qt.qtorq.pipeline.test_registered_hdbs_that_refused_reload_nothing_and_say_so:{[t]
    saved:.qetl.log.ch.err;
    `.qetl.log.ch.err set {[c;m;d] .qt.qtorq.pipeline.errs_seen,:enlist m};
    .qt.qtorq.pipeline.errs_seen:();
    n:.qtorq.reload_handles[2;()];
    `.qetl.log.ch.err set saved;
    .qunit.assertEquals[n;`registered`opened`reloaded!2 0 0;"two registered, none reloaded - owed (#1084)"];
    .qunit.assertTrue[any .qt.qtorq.pipeline.errs_seen like "hdb reload: could not open a handle to every registered hdb*";
        "the refusal is an error naming its likely cause"]};

.qt.qtorq.pipeline.test_no_hdb_running_is_not_an_error:{[t]
    saved:.qetl.log.ch.err;
    `.qetl.log.ch.err set {[c;m;d] .qt.qtorq.pipeline.errs_seen,:enlist m};
    .qt.qtorq.pipeline.errs_seen:();
    n:.qtorq.reload_handles[0;()];
    `.qetl.log.ch.err set saved;
    .qunit.assertEquals[(n;count .qt.qtorq.pipeline.errs_seen);(`registered`opened`reloaded!0 0 0;0);"none registered: nothing to do, nothing wrong"]};

.qt.qtorq.pipeline.test_every_opened_hdb_is_asked_to_reload_today:{[t]
    .qt.qtorq.pipeline.reload_seen:();
    n:.qtorq.reload_handles[2;(.qt.qtorq.pipeline.hdb_ok;.qt.qtorq.pipeline.hdb_ok)];
    .qunit.assertEquals[(n`reloaded;.qt.qtorq.pipeline.reload_seen);(2;2#enlist (`reload;.z.d));"both reloaded, with today's date"]};

.qt.qtorq.pipeline.test_a_reload_that_throws_counts_as_not_reloaded:{[t]
    saved:.qetl.log.ch.err;
    `.qetl.log.ch.err set {[c;m;d] .qt.qtorq.pipeline.errs_seen,:enlist m};
    .qt.qtorq.pipeline.errs_seen:();
    n:.qtorq.reload_handles[2;(.qt.qtorq.pipeline.hdb_ok;.qt.qtorq.pipeline.hdb_broken)];
    `.qetl.log.ch.err set saved;
    .qunit.assertEquals[(n;.qt.qtorq.pipeline.errs_seen);(`registered`opened`reloaded!2 2 1;enlist "hdb reload failed");"one reloaded, one logged as failed"]};

/ #3506: discovery connects a process to the types in .servers.CONNECTIONS and no others. A backfill's was empty, so it
/ registered for nothing, reload_hdb saw no HDB registered and the run reported its rows queryable.
.qt.qtorq.pipeline.test_a_backfill_asks_discovery_for_the_hdbs_and_keeps_what_it_asked_for:{[t]
    had:@[{key x};`.servers;{[e] `symbol$()}];
    was:$[`CONNECTIONS in had; (1b;.servers.CONNECTIONS); (0b;::)];
    `.servers.CONNECTIONS set `symbol$();
    empty:.qtorq.connect_hdbs[];
    `.servers.CONNECTIONS set `tickerplant;
    both:.qtorq.connect_hdbs[];
    again:.qtorq.connect_hdbs[];
    $[first was; `.servers.CONNECTIONS set last was; ![`.servers;();0b;enlist `CONNECTIONS]];
    .qunit.assertEquals[empty;`hdb`gateway;"a process that asked for nothing now asks for the HDBs and the gateways"];
    .qunit.assertEquals[both;`tickerplant`hdb`gateway;"and what it had asked for stays"];
    .qunit.assertEquals[again;both;"asking twice adds nothing"]};

/ reload_hdb itself, not only reload_handles: the tests above never reached
/ its own lookup, and that lookup is what failed - `where proctype=hdb_type`
/ inside an exec does not find .qtorq.hdb_type from a .qtorq function, so
/ every backfill's on_ready logged error="hdb_type" after writing its rows.
/ TorQ's server registry and connection lookup are stood in for, and put
/ back (or removed, when this process had none) whatever the call does.
.qt.qtorq.pipeline.test_reload_hdb_asks_every_registered_hdb_and_nothing_else:{[t]
    had:@[{key x};`.servers;{[e] `symbol$()}];
    keep:{[had;n] $[n in had; (1b;.servers n); (0b;::)]}[had] each `SERVERS`getservers;
    `.servers.SERVERS set ([] procname:`hdb1`hdb2`rdb1; proctype:`hdb`hdb`rdb; w:3#0Ni);
    `.qt.qtorq.pipeline.asked set ();
    / Parameter names that are not builtins: `by` (a qSQL keyword) and `attr`
    / each throw 'match as a parameter name.
    `.servers.getservers set {[field;wanted;attrs;autoopen;onlyone]
        .qt.qtorq.pipeline.asked,:enlist (field;wanted);
        ([] w:$[wanted~`hdb; (.qt.qtorq.pipeline.hdb_ok;.qt.qtorq.pipeline.hdb_ok); wanted~`gateway; enlist .qt.qtorq.pipeline.hdb_ok; ()])};
    .qt.qtorq.pipeline.reload_seen:();
    n:@[.qtorq.reload_hdb;::;{[e] `threw,e}];
    {[nm;k] $[first k; (` sv `.servers,nm) set last k; ![`.servers;();0b;enlist nm]]}'[`SERVERS`getservers;keep];
    .qunit.assertEquals[n;`registered`opened`reloaded!2 2 2;"both registered HDBs are counted and reloaded - no hdb_type error"];
    .qunit.assertEquals[.qt.qtorq.pipeline.asked;(`proctype`hdb;`proctype`gateway);"the HDBs and then the gateways are looked up, not the rdb"];
    / wdb #4: a gateway routes by the dates its servers held when it last asked; reloadend makes it ask again
    .qunit.assertEquals[.qt.qtorq.pipeline.reload_seen;(2#enlist (`reload;.z.d)),enlist (`reloadend;`);"each hdb is sent today's reload, then the gateway reloadend"]};

.qt.qtorq.pipeline.test_a_gateway_that_fails_reloadend_is_logged_not_fatal:{[t]
    saved:.qetl.log.ch.err;
    `.qetl.log.ch.err set {[c;m;d] .qt.qtorq.pipeline.errs_seen,:enlist m};
    .qt.qtorq.pipeline.errs_seen:();
    n:.qtorq.inform_gateways (.qt.qtorq.pipeline.hdb_ok;.qt.qtorq.pipeline.hdb_broken);
    `.qetl.log.ch.err set saved;
    .qunit.assertEquals[(n;.qt.qtorq.pipeline.errs_seen);(1;enlist "gateway reloadend failed");"one told, one logged"]};

/ #3106: every reload uqf sends holds the root exclusively, so it never maps a partition mid-swap.
.qt.qtorq.pipeline.test_reload_hdb_held_reloads_with_the_root_held_and_waits_for_a_claim:{[t]
    root:hsym `$(first system"mktemp -d"),"/hdb";
    saved:.qtorq.reload_hdb;
    `.qt.qtorq.pipeline.root set root;
    `.qtorq.reload_hdb set {[] (not ()~key hsym `$.qetl.io.hdb_lock .qt.qtorq.pipeline.root; `registered`opened`reloaded!1 1 1)};
    got:.qtorq.reload_hdb_held root;
    .qunit.assertEquals[got;(1b;`registered`opened`reloaded!1 1 1);"the reload is sent holding the root lock, and its counts come back"];
    .qunit.assertTrue[()~key hsym `$.qetl.io.hdb_lock root;"and the hold is given up"];
    / a live claim of another process holds the reload off: refused after the wait, nothing sent
    other:"J"$first system"ps -o ppid= -p ",string .z.i;
    e:.qetl.io.claim_take[root;`$"trade/*";0D;other];
    w:.qetl.io.hdb_lock_wait;
    .qetl.io.hdb_lock_wait:0D00:00:00.2;
    `.qt.qtorq.pipeline.sent set 0b;
    `.qtorq.reload_hdb set {`.qt.qtorq.pipeline.sent set 1b; ()};
    r:@[.qtorq.reload_hdb_held;root;{[e] `threw,e}];
    .qetl.io.hdb_lock_wait:w;
    .qetl.io.claim_give e;
    `.qtorq.reload_hdb set saved;
    .qunit.assertTrue[(first r)~`threw;"a writer's claim holds the reload off"];
    .qunit.assertEquals[.qt.qtorq.pipeline.sent;0b;"and nothing is sent while it does"]}

/ Temp password files for the credential tests.
.qt.qtorq.pipeline.pwfile:{[name;line] f:hsym `$(first system"mktemp -d"),"/",name; f 0: enlist line; f}

.qt.qtorq.pipeline.test_a_process_with_no_password_file_of_its_own_adopts_the_fallback:{[t]
    fb:.qt.qtorq.pipeline.pwfile["metrics.txt";"metrics:pass"];
    c:.qtorq.credential_from[`:/no/such/backfill.txt`:/no/such/backfilldeals1.txt;fb];
    .qunit.assertEquals[c;`source`userpass!(`adopted;`$"metrics:pass");"the ETL identity the access list accepts"]};

.qt.qtorq.pipeline.test_a_password_file_of_its_own_stands:{[t]
    own:.qt.qtorq.pipeline.pwfile["backfill.txt";"backfill:secret"];
    fb:.qt.qtorq.pipeline.pwfile["metrics.txt";"metrics:pass"];
    c:.qtorq.credential_from[(own;`:/no/such/backfilldeals1.txt);fb];
    .qunit.assertEquals[c;`source`userpass!(`own;`);"a deployment's own file is not overridden"]};

/ load_source_settings asks TorQ which sources.csv its config layers select
/ (.proc.getconfigfile) and loads it (#718). TorQ is stood in for here: the
/ function is one call to the layer lookup and one to .qetl.source, and only
/ the lookup needs a TorQ process.
.qt.qtorq.pipeline.with_config_file:{[path;f]
    had:`getconfigfile in key `.proc;
    old:$[had; .proc.getconfigfile; ::];
    .proc.getconfigfile:{[path;name] enlist path}[path];
    r:@[f;::;{[e] (`threw;e)}];
    .qetl.source.clear_settings[];
    $[had; .proc.getconfigfile:old; ![`.proc;();0b;enlist `getconfigfile]];
    r}

.qt.qtorq.pipeline.test_load_source_settings_loads_the_file_the_config_layers_select:{[t]
    f:hsym `$(first system"mktemp -d"),"/sources.csv";
    f 0: ("source,transport,setting,secret_env";"demo_deals,ipc,localhost:5010,");
    / Two statements, not (load[];configured[]): a list's items evaluate right
    / to left, so that would ask what is configured before anything loaded.
    r:.qt.qtorq.pipeline.with_config_file[f;{n:.qtorq.load_source_settings[]; (n;.qetl.source.configured[])}];
    .qunit.assertEquals[r;(1;enlist `demo_deals);"one source configured, from the selected file"]};

.qt.qtorq.pipeline.test_load_source_settings_with_no_file_in_any_layer_configures_nothing:{[t]
    r:.qt.qtorq.pipeline.with_config_file[`:/no/such/dir/sources.csv;{.qtorq.load_source_settings[]}];
    .qunit.assertEquals[r;0;"no file is not an error: every source runs as before"]};

/ TorQ's .proc.getconfig[path;2] returns PLAIN symbols (no leading colon), and
/ key of one is () even when the file exists (#1305).
.qt.qtorq.pipeline.test_a_password_file_given_as_torqs_plain_symbol_stands:{[t]
    own:.qt.qtorq.pipeline.pwfile["backfill.txt";"backfill:secret"];
    plain:`$1_string own;
    .qunit.assertEquals[key plain;();"precondition: key sees nothing at a colon-less path"];
    fb:.qt.qtorq.pipeline.pwfile["metrics.txt";"metrics:pass"];
    c:.qtorq.credential_from[enlist plain;fb];
    .qunit.assertEquals[c;`source`userpass!(`own;`);"an existing file stands whichever way the path is spelled"]};

.qt.qtorq.pipeline.test_no_fallback_to_adopt_is_reported_not_guessed:{[t]
    .qunit.assertEquals[.qtorq.credential_from[();`:/no/such/metrics.txt];`source`userpass!(`missing;`);
        "missing, so the caller warns rather than connecting as torquser"]};

/ --- earlier_days: the logs of the days a carrying job was down (#1072) -----

/ A stand-in plant log root in TorQ's segmented layout: <root>/<plant>_<date>/,
/ one log per table and period, named <plant>_<table><time>, and a `stpmeta`
/ table listing them. Each message is what .u.upd received - (`upd;table;
/ list of columns), `time` first - appended the way the plant appends, so
/ -11! reads it back.
.qt.qtorq.pipeline.write_log:{[dir;name;msgs]
    p:` sv dir,name;
    p set ();
    h:hopen p;
    {[h;m] h enlist (`upd;m 0;m 1)}[h] each msgs;
    hclose h;
    p}

.qt.qtorq.pipeline.plant_root:{[]
    root:hsym `$first system "mktemp -d";
    d1:` sv root,`stp1_2026.10.08;
    d2:` sv root,`stp1_2026.10.09;
    system "mkdir -p ",1_string d1;
    system "mkdir -p ",1_string d2;
    / day one: positions rolled over two periods, plus a table nobody wants
    a:.qt.qtorq.pipeline.write_log[d1;`stp1_pos20261008000000;enlist (`pos;(enlist 2026.10.08D01:00:00;enlist `EURUSD;enlist 5e5))];
    b:.qt.qtorq.pipeline.write_log[d1;`stp1_pos20261008120000;enlist (`pos;(enlist 2026.10.08D13:00:00;enlist `EURUSD;enlist 1e5))];
    c:.qt.qtorq.pipeline.write_log[d1;`stp1_fill20261008000000;enlist (`fill;(enlist 2026.10.08D02:00:00;enlist `GBPUSD;enlist 2e5))];
    other_log:.qt.qtorq.pipeline.write_log[d1;`stp1_other20261008000000;enlist (`other;(enlist 2026.10.08D03:00:00;enlist `X;enlist 1e0))];
    listing:([] seq:1 2 1 1i; logname:a,b,c,other_log; tbls:(enlist `pos;enlist `pos;enlist `fill;enlist `other);
        schema:.qt.qtorq.pipeline.schema_of each (enlist `pos;enlist `pos;enlist `fill;enlist `other));
    (` sv d1,`stpmeta) set listing;
    / day two: only a fill; its stpmeta lists a log that was lost
    e:.qt.qtorq.pipeline.write_log[d2;`stp1_fill20261009000000;enlist (`fill;(enlist 2026.10.09D02:00:00;enlist `GBPUSD;enlist 3e5))];
    (` sv d2,`stpmeta) set ([] seq:1 1i; logname:e,` sv d2,`stp1_pos_lost; tbls:(enlist `fill;enlist `pos); schema:.qt.qtorq.pipeline.schema_of each (enlist `fill;enlist `pos));
    root}

/ What stpmeta records beside a log: its tables, each as an empty table.
.qt.qtorq.pipeline.schema_of:{[tbls] (),tbls!{[t] ([] time:`timestamp$(); sym:`symbol$(); qty:`float$())} each (),tbls}

.qt.qtorq.pipeline.test_the_plants_day_directory_is_procname_underscore_date:{[t]
    .qunit.assertEquals[.qtorq.day_dir[`$"/data/tplogs";`stp1;2026.10.09];`$":/data/tplogs/stp1_2026.10.09";"stplog.q createdld"];
    .qunit.assertEquals[.qtorq.day_dir[`$":/data/tplogs";`stp1;2026.10.09];`$":/data/tplogs/stp1_2026.10.09";"a root already a file symbol is not hsym'd twice"]};

.qt.qtorq.pipeline.test_earlier_days_returns_the_wanted_tables_across_days_in_order_as_tables:{[t]
    root:.qt.qtorq.pipeline.plant_root[];
    m:.qtorq.earlier_days[root;`stp1;`pos`fill;2026.10.08;2026.10.09];
    .qunit.assertEquals[m[;0];`pos`fill`pos`fill;
        "day one by time (pos 01:00, fill 02:00, pos 13:00), then day two - and the unwanted table never"];
    .qunit.assertEquals[m 0;(`pos;([] time:enlist 2026.10.08D01:00:00; sym:enlist `EURUSD; qty:enlist 5e5));
        "the columns a log holds come back named, as the table a live batch is"];
    .qunit.assertEquals[sum (raze m[;1])`qty;sum 5e5 2e5 1e5 3e5;"nothing dropped or doubled"]};

.qt.qtorq.pipeline.test_earlier_days_reads_only_the_days_asked_for:{[t]
    root:.qt.qtorq.pipeline.plant_root[];
    m:.qtorq.earlier_days[root;`stp1;enlist `pos;2026.10.09;2026.10.09];
    .qunit.assertEquals[m;();"day two lost its pos log, and day one was not asked for"]};

.qt.qtorq.pipeline.test_earlier_days_returns_what_exists_when_a_log_or_a_day_is_missing:{[t]
    root:.qt.qtorq.pipeline.plant_root[];
    m:.qtorq.earlier_days[root;`stp1;`pos`fill;2026.10.07;2026.10.10];
    .qunit.assertEquals[count m;4;"days 07 and 10 have no directory, one log of 09 is gone - the other four messages are still there"]};

.qt.qtorq.pipeline.test_earlier_days_with_no_log_root_is_empty_not_an_error:{[t]
    .qunit.assertEquals[.qtorq.earlier_days[`:/no/such/root;`stp1;enlist `pos;2026.10.08;2026.10.09];();"nothing to replay"]};

.qt.qtorq.pipeline.test_earlier_days_leaves_the_root_upd_alone:{[t]
    root:.qt.qtorq.pipeline.plant_root[];
    `upd set {[t;x] `mine};
    .qtorq.earlier_days[root;`stp1;enlist `pos;2026.10.08;2026.10.08];
    r:(get `upd)[1;2];
    ![`.;();0b;enlist `upd];
    .qunit.assertEquals[r;`mine;"the job's own upd is put back after the logs are read"]};

/ OPSSCR-6: housekeeping's tplogzip leaves stpmeta.gz and no stpmeta; that day was read as absent
.qt.qtorq.pipeline.test_a_gzipped_plant_day_is_refused_by_name_not_read_as_absent:{[t]
    root:.qt.qtorq.pipeline.plant_root[];
    d:` sv root,`stp1_2026.10.09;
    system "gzip ",1_string ` sv d,`stpmeta;
    .qunit.assertThrows[{.qtorq.earlier_days[x;`stp1;`pos`fill;2026.10.08;2026.10.09]};root;
        "*stp1_2026.10.09 was gzipped by housekeeping*";
        "the zipped day is named, not skipped"];
    hooks:.qtorq.plant_hooks[.qt.qtorq.pipeline.ask[root;` sv root,`stp1_2026.10.10];`pos`fill];
    .qunit.assertEquals[hooks[`has_log] 2026.10.09;0b;"no log it can read, so never caught up"];
    .qunit.assertEquals[hooks[`has_log] 2026.10.08;1b;"the day left plain still has its logs"]};

/ --- the recorded schema names an old log's columns (#1205) -------------------

/ A one-day plant root with one pos log, a given recorded schema and message.
.qt.qtorq.pipeline.one_log_root:{[schema;msg;withschema]
    root:hsym `$first system "mktemp -d";
    d:` sv root,`stp1_2026.10.08;
    system "mkdir -p ",1_string d;
    a:.qt.qtorq.pipeline.write_log[d;`stp1_pos20261008000000;enlist (`pos;msg)];
    (` sv d,`stpmeta) set $[withschema;
        ([] seq:enlist 1i; logname:enlist a; tbls:enlist enlist `pos; schema:enlist (enlist `pos)!enlist schema);
        ([] seq:enlist 1i; logname:enlist a; tbls:enlist enlist `pos)];
    root}

.qt.qtorq.pipeline.test_a_table_whose_columns_changed_between_days_is_named_by_each_days_schema:{[t]
    root:hsym `$first system "mktemp -d";
    d1:` sv root,`stp1_2026.10.08;
    d2:` sv root,`stp1_2026.10.09;
    system "mkdir -p ",1_string d1;
    system "mkdir -p ",1_string d2;
    / day one: time, sym, qty. A release then reorders them and adds a column.
    s1:([] time:`timestamp$(); sym:`symbol$(); qty:`float$());
    s2:([] time:`timestamp$(); qty:`float$(); sym:`symbol$(); venue:`symbol$());
    a:.qt.qtorq.pipeline.write_log[d1;`stp1_pos20261008000000;enlist (`pos;(enlist 2026.10.08D01:00:00;enlist `EURUSD;enlist 5e5))];
    b:.qt.qtorq.pipeline.write_log[d2;`stp1_pos20261009000000;enlist (`pos;(enlist 2026.10.09D01:00:00;enlist 7e5;enlist `GBPUSD;enlist `lse))];
    (` sv d1,`stpmeta) set ([] seq:enlist 1i; logname:enlist a; tbls:enlist enlist `pos; schema:enlist (enlist `pos)!enlist s1);
    (` sv d2,`stpmeta) set ([] seq:enlist 1i; logname:enlist b; tbls:enlist enlist `pos; schema:enlist (enlist `pos)!enlist s2);
    m:.qtorq.earlier_days[root;`stp1;enlist `pos;2026.10.08;2026.10.09];
    .qunit.assertEquals[m 0;(`pos;([] time:enlist 2026.10.08D01:00:00; sym:enlist `EURUSD; qty:enlist 5e5));
        "the old log is named as it was written"];
    .qunit.assertEquals[m 1;(`pos;([] time:enlist 2026.10.09D01:00:00; qty:enlist 7e5; sym:enlist `GBPUSD; venue:enlist `lse));
        "and the new one by its own schema, with the extra column - not by either day's guess"]};

.qt.qtorq.pipeline.test_a_log_that_disagrees_with_its_recorded_schema_is_refused_with_both_counts:{[t]
    s:([] time:`timestamp$(); sym:`symbol$(); qty:`float$());
    root:.qt.qtorq.pipeline.one_log_root[s;(enlist 2026.10.08D01:00:00;enlist `EURUSD);1b];
    .qunit.assertThrows[{.qtorq.earlier_days[x;`stp1;enlist `pos;2026.10.08;2026.10.08]};root;
        "*recorded 3 columns for pos (time, sym, qty) but its messages hold 2*";
        "never padded or truncated"]};

.qt.qtorq.pipeline.test_an_stpmeta_with_no_schema_is_refused_not_guessed_from_the_plant:{[t]
    s:([] time:`timestamp$(); sym:`symbol$(); qty:`float$());
    root:.qt.qtorq.pipeline.one_log_root[s;(enlist 2026.10.08D01:00:00;enlist `EURUSD;enlist 5e5);0b];
    .qunit.assertThrows[{.qtorq.earlier_days[x;`stp1;enlist `pos;2026.10.08;2026.10.08]};root;
        "*records no schema*";
        "loud, naming the file"]};

/ --- the plant's day and its logs, for catch_up (#1211) ------------------------

/ A plant that answers for `root` while its current day directory is `dldir`.
.qt.qtorq.pipeline.ask:{[root;dldir] {[r;d;unused] (r;`stp1;d)}[root;dldir]}

.qt.qtorq.pipeline.test_the_day_a_plant_directory_is_for_is_the_date_it_ends_in:{[t]
    .qunit.assertEquals[.qtorq.dir_day `$":/data/tplogs/stp1_2026.10.09";2026.10.09;"the plant's own naming"]};

.qt.qtorq.pipeline.test_a_directory_given_as_a_string_names_one_day_not_ten_null_ones:{[t]
    / #3542 SC-11: `string` of a string is one string per character
    .qunit.assertEquals[.qtorq.dir_day ":/data/tplogs/stp1_2026.10.09";2026.10.09;"a string reads as the symbol does"]};

.qt.qtorq.pipeline.test_plant_roll_is_a_day_before_the_plants_next_roll:{[t]
    / the plant's own boundary, whatever zone the host or this process is in (#2191)
    .qunit.assertEquals[.qtorq.plant_roll {[q] (2026.10.11D00:00:00;0D 0D;0Np)};2026.10.10D00:00:00;"a plant that keeps no log record: its next roll less a day"]};

/ #3261: on the day a roll zone springs forward the day is 23 hours long: London's next roll is 23:00 UTC, and the log
/ began at the previous local midnight, 00:00 UTC - not a whole day before.
.qt.qtorq.pipeline.test_plant_roll_moves_with_the_roll_zones_offset_change:{[t]
    .qunit.assertEquals[.qtorq.plant_roll {[q] (2026.03.29D23:00:00;0D01 0D;0Np)};2026.03.29D00:00:00;"spring forward: 23 hours"];
    .qunit.assertEquals[.qtorq.plant_roll {[q] (2026.10.26D00:00:00;0D 0D01;0Np)};2026.10.24D23:00:00;"fall back: 25 hours"]};

/ #3342 TIME3-1: TorQ computes each roll with the offset in force at the PREVIOUS roll, so a 17:00 New York plant rolled at 22:00 UTC on
/ 2026-03-08, and twice on 2026-11-01 (21:00 and 22:00 UTC). Derived from its next roll and the zone's rules the start was an hour early on
/ 03-08 and 24 hours early for the one-hour log of 11-01. The plant's own record of when it opened the day's logs is the answer.
.qt.qtorq.pipeline.test_plant_roll_is_when_the_plant_opened_the_days_logs:{[t]
    .qunit.assertEquals[.qtorq.plant_roll {[q] (2026.03.09D21:00:00;-0D04 -0D04;2026.03.08D22:00:00;-0D04 -0D05;0D17)};2026.03.08D22:00:00;"spring: the roll ran at 22:00 UTC, not the rules' 21:00"];
    .qunit.assertEquals[.qtorq.plant_roll {[q] (2026.11.01D22:00:00;-0D05 -0D04;2026.11.01D21:00:00;-0D05 -0D04;0D17)};2026.11.01D21:00:00;"the one-hour log of 11-01 began at 21:00 that day, not a day before"]};

/ #3383: the STP opens the new day's logs after its end of day, a timer tick and the end-of-day work past the roll.
/ That instant is not the boundary: bars took it as closed_before and refused the new day's whole first window.
.qt.qtorq.pipeline.test_plant_roll_is_the_roll_the_days_logs_opened_after:{[t]
    .qunit.assertEquals[.qtorq.plant_roll {[q] (2026.10.11D00:00:00;0D 0D;2026.10.10D00:00:00.300;0D 0D;0D)};2026.10.10D00:00:00;"opened 0.3s after the roll: the roll"];
    .qunit.assertEquals[.qtorq.plant_roll {[q] (2026.03.09D21:00:00;-0D04 -0D04;2026.03.08D22:00:02;-0D04 -0D05;0D17)};2026.03.08D22:00:00;"spring: the roll at the previous roll's offset, 22:00"];
    .qunit.assertEquals[.qtorq.plant_roll {[q] (2026.03.10D21:00:00;-0D04 -0D04;2026.03.09D21:00:02;-0D04 -0D04;0D17)};2026.03.09D21:00:00;"the day after, 21:00"];
    .qunit.assertEquals[.qtorq.plant_roll {[q] (2026.11.01D22:00:00;-0D05 -0D04;2026.11.01D21:00:01;-0D05 -0D04;0D17)};2026.11.01D21:00:00;"the first of 11-01's two rolls"];
    .qunit.assertEquals[.qtorq.plant_roll {[q] (2026.11.02D22:00:00;-0D05 -0D05;2026.11.01D22:00:01;-0D05 -0D04;0D17)};2026.11.01D22:00:00;"and the second"]};

.qt.qtorq.pipeline.test_a_log_opened_long_after_any_roll_began_when_it_opened:{[t]
    / a plant started mid-day with no record on disk: its log holds nothing from before it opened
    .qunit.assertEquals[.qtorq.plant_roll {[q] (2026.10.11D00:00:00;0D 0D;2026.10.10D11:30:00;0D 0D;0D)};2026.10.10D11:30:00;"not floored to the roll eleven hours before"];
    .qunit.assertEquals[.qtorq.roll_boundary[2026.10.10D00:00:00+.qtorq.roll_settle;0D 0D;0D];2026.10.10D00:00:00;"at the settle limit, still the roll"];
    .qunit.assertEquals[.qtorq.roll_boundary[2026.10.10D00:00:00.000000001+.qtorq.roll_settle;0D 0D;0D];2026.10.10D00:00:00.000000001+.qtorq.roll_settle;"past it, the opening instant"]};

/ The plant side of plant_roll, run here against a stand-in of the STP's state (put back after): the earliest log it opened, in UTC.
.qt.qtorq.pipeline.test_plant_roll_reads_the_stps_log_record:{[t]
    names:`.stpm.metatable`.eodtime.dailyadj`.eodtime.rolltimezone`.eodtime.rolltimeoffset`.tz.t;
    had:{[n] @[{[n] (1b;get n)};n;{[e] (0b;::)}]} each names;
    `.eodtime.dailyadj set 0D;
    `.eodtime.rolltimezone set `uqf_roll;
    `.eodtime.rolltimeoffset set 0D17;
    `.tz.t set ([] timezoneID:enlist `uqf_roll; gmtDateTime:enlist 1970.01.01D00:00:00.000000000; adjustment:enlist -0D05);
    `.stpm.metatable set ([] seq:1 2i; logname:`a`b; start:2026.03.08D22:00:00.001 2026.03.08D23:00:00);
    got:@[{.qtorq.plant_roll {[q] value ssr[q;".eodtime.nextroll";"2026.03.09D21:00:00"]}};::;{[e] `threw,e}];
    {[n;h] $[first h; n set last h; ![` sv -1_` vs n;();0b;enlist last ` vs n]]}'[names;had];
    .qunit.assertEquals[got;2026.03.08D22:00:00;"the earliest log the STP opened today, a millisecond after the 17:00 New York roll it stands for"]};

.qt.qtorq.pipeline.test_plant_day_is_the_day_of_the_plants_current_log_directory:{[t]
    root:.qt.qtorq.pipeline.plant_root[];
    hooks:.qtorq.plant_hooks[.qt.qtorq.pipeline.ask[root;` sv root,`stp1_2026.10.08];`pos`fill];
    .qunit.assertEquals[hooks[`plant_day][];2026.10.08;"asked of the plant, not read off the job's clock"]};

.qt.qtorq.pipeline.test_has_log_is_true_for_a_day_with_a_log_and_false_for_one_without:{[t]
    root:.qt.qtorq.pipeline.plant_root[];
    hooks:.qtorq.plant_hooks[.qt.qtorq.pipeline.ask[root;` sv root,`stp1_2026.10.09];`pos`fill];
    .qunit.assertEquals[hooks[`has_log] 2026.10.08;1b;"day one has its logs"];
    .qunit.assertEquals[hooks[`has_log] 2026.10.07;0b;"no directory, no log"];
    h2:.qtorq.plant_hooks[.qt.qtorq.pipeline.ask[root;` sv root,`stp1_2026.10.09];enlist `pos];
    .qunit.assertEquals[h2[`has_log] 2026.10.09;0b;"day two's only pos log was lost: the file must be there, not just listed"]};

/ earlier_days replays what it can of a day whose logs are gone in part or cut off, and says nothing: this does.
.qt.qtorq.pipeline.test_log_fault_names_a_days_missing_or_torn_logs:{[t]
    root:.qt.qtorq.pipeline.plant_root[];
    hooks:.qtorq.plant_hooks[.qt.qtorq.pipeline.ask[root;` sv root,`stp1_2026.10.10];`pos`fill];
    .qunit.assertEquals[hooks[`log_fault] each 2026.10.07 2026.10.08;("";"");"a day with no logs is has_log's to report, and a whole one has none"];
    .qunit.assertTrue[(hooks[`log_fault] 2026.10.09) like "its log */stp1_pos_lost is gone";"a listed log that is not there"];
    f:` sv root,`stp1_2026.10.08`stp1_fill20261008000000;
    f 1: -4_read1 f;
    .qunit.assertTrue[(hooks[`log_fault] 2026.10.08) like "its log */stp1_fill20261008000000 is cut off after 0 whole message(s)";"and one cut off part way"]};

/ The hooks keep where the plant's logs are, and kept its day with it: a roll while a job caught up was never seen.
.qt.qtorq.pipeline.test_plant_day_is_asked_again_each_time:{[t]
    root:.qt.qtorq.pipeline.plant_root[];
    `.qt.qtorq.pipeline.on_day set `stp1_2026.10.08;
    hooks:.qtorq.plant_hooks[{[root;unused] (root;`stp1;` sv root,.qt.qtorq.pipeline.on_day)}[root];enlist `pos];
    a:hooks[`plant_day][];
    `.qt.qtorq.pipeline.on_day set `stp1_2026.10.09;
    .qunit.assertEquals[(a;hooks[`plant_day][]);2026.10.08 2026.10.09;"the day the plant is on now"]};

.qt.qtorq.pipeline.test_a_subscription_answers_the_day_of_the_log_it_replayed:{[t]
    was:.qtorq.subscribe_tables;
    logs:((3;`:/tplogs/stp1_2026.10.08/stp1_pos1);(0Wj;`:/tplogs/stp1_2026.10.09/stp1_pos2));
    .qtorq.subscribe_tables:{[logs;nm;tbls;replay] if[replay; `.qtorq.replayed_day set .qtorq.day_of_logs logs]}[logs];
    r:.qtorq.subscribe_on_day[`j;enlist `pos] each 10b;
    .qtorq.subscribe_tables:was;
    .qunit.assertEquals[r;(2026.10.09;0Nd);"the latest its files say, and none without a replay"];
    .qunit.assertEquals[.qtorq.day_of_logs each (();enlist (1;"x"));0N 0Nd;"nor for a list that names no file"]};

/ A carrying job killed right after it published its opening snapshot: its next run replayed the log without the snapshot, which the
/ plant had not published yet, took it for its own echo when it arrived, and lost the book.
.qt.qtorq.pipeline.test_the_plant_publishes_what_waits_before_a_replay_is_asked_for:{[t]
    `.qt.qtorq.pipeline.order set `symbol$(); was:.qtorq.subscribe_tables; had:@[get;`.sub.getsubscriptionhandles;::];
    .qtorq.subscribe_tables:{[nm;tbls;replay] .qt.qtorq.pipeline.order,:`subscribed};
    .sub.getsubscriptionhandles:{[a;b;c] ([] procname:enlist `stp1; w:enlist {[q] .qt.qtorq.pipeline.order,:$[q like "*.stplg.ts .proc.cp*"; `flushed; `other]})};
    .qtorq.subscribe_on_day[`j;enlist `pos] each 10b;
    .sub.getsubscriptionhandles:{[a;b;c] '"no plant"}; .qtorq.subscribe_on_day[`j;enlist `pos;1b];
    .qtorq.subscribe_tables:was; $[had~(::); ![`.sub;();0b;enlist `getsubscriptionhandles]; .sub.getsubscriptionhandles:had];
    .qunit.assertEquals[.qt.qtorq.pipeline.order;`flushed`subscribed`subscribed`subscribed;"first, for a replay only; one that cannot be asked leaves the subscription its own refusal"]};

/ The #1190 case on TorQ: the job's clock is a day ahead of a plant that has
/ not rolled. Logs for the 8th and the 9th, plant still on the 9th, marker the
/ 7th: the 9th is the log `subscribe` replays, so catch_up reads the 8th only.
.qt.qtorq.pipeline.test_a_torq_restart_between_local_midnight_and_the_plant_roll_replays_each_log_once:{[t]
    root:.qt.qtorq.pipeline.plant_root[];
    hooks:.qtorq.plant_hooks[.qt.qtorq.pipeline.ask[root;` sv root,`stp1_2026.10.09];`pos`fill];
    / its own status directory: it used to inherit the one an earlier suite
    / set, and failed ('os) when it ran first (#1412 orders suites by name)
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    p:.qetl.job.stream.carry_marker_path `fx_positions;
    system "mkdir -p ",.qetl.job.bounded.state.lock_dir[];
    system "rm -f ",p,"*";
    .qetl.job.bounded.state.durable_set[p;([] last_end_of_day:enlist 2026.10.07)];
    .qt.qtorq.pipeline.replayed:();
    h:{[tb;x] .qt.qtorq.pipeline.replayed,:enlist (tb;count x)};
    n:.qetl.job.stream.catch_up[`fx_positions;hooks;`pos`fill;h];
    system "rm -f ",p,"*";
    .qetl.job.stream.reset `fx_positions;
    .qunit.assertEquals[n;3;"day one's three messages (pos, fill, pos); day two is the live log's"];
    .qunit.assertEquals[sum .qt.qtorq.pipeline.replayed[;1];3;"each row once"]};

/ --- the hooks exist before connect has run (#1219) -------------------------

/ The TorQ stream process's transport, loaded from the process file itself:
/ the definitions between its switch into .qproc.stream and the switch back,
/ without the lines that start the process. Each line starting in a letter (a
/ top-level definition) is
/ qualified instead of entered by a context switch, so it loads the same
/ where nested contexts are not supported.
.qt.qtorq.pipeline.load_stream_transport:{[]
    ls:read0 `:scripts/processes/torq_stream.q;
    / the first definition; a flattened copy has no context switch to find
    from_i:first where ls like "*which_job:{*";
    to_i:first where (ls like "?d .") and (til count ls)>from_i;
    body:from_i _ to_i # ls;
    body:{$[(first x) in .Q.a; ".qproc.stream.",x; x]} each body;
    f:hsym `$(first system "mktemp -d"),"/stream_transport.q";
    f 0: body;
    system "l ",1_string f}

.qt.qtorq.pipeline.test_a_transport_built_before_connect_has_its_recovery_hooks_and_they_answer_after:{[t]
    .qt.qtorq.pipeline.load_stream_transport[];
    / as at process start: nothing has set the handle
    if[`h in key `.qproc.stream; delete h from `.qproc.stream];
    root:.qt.qtorq.pipeline.plant_root[];
    dir:` sv root,`stp1_2026.10.09;
    saved:.qtorq.connect_etl;
    `.qt.qtorq.pipeline.connected set 0;
    .qtorq.connect_etl:{[root;dir;job] `.qt.qtorq.pipeline.connected set 1+.qt.qtorq.pipeline.connected; {[root;dir;q] (root;`stp1;dir)}[root;dir]}[root;dir];
    subs:.qetl.job.stream.subscriptions;
    .qetl.job.stream.subscriptions:{[job] `pos`fill};  / the tables this stand-in plant logs
    tr:.qproc.stream.transport `fx_positions;
    .qetl.job.stream.subscriptions:subs;
    .qunit.assertEquals[.qt.qtorq.pipeline.connected;0;"building the transport does not connect: start does, after on_start"];
    .qunit.assertEquals[all `earlier_days`plant_day`has_log in key tr;1b;"the hooks are there at build time, with the handle unset"];
    / connect, which is the only thing that sets the handle
    tr[`connect][];
    .qtorq.connect_etl:saved;
    .qunit.assertEquals[.qt.qtorq.pipeline.connected;1;"connect connects, once"];
    .qunit.assertEquals[tr[`plant_day][];2026.10.09;"asked of the plant now that there is one"];
    .qunit.assertEquals[tr[`has_log] 2026.10.08;1b;"and the plant's day-one logs are there"];
    .qunit.assertEquals[tr[`has_log] 2026.10.07;0b;"and none for a day without a directory"];
    .qunit.assertEquals[count tr[`earlier_days][`pos`fill;2026.10.08;2026.10.08];3;"and the earlier days read from them"]}

.qt.qtorq.pipeline.test_a_plant_that_cannot_answer_costs_the_call_not_the_job:{[t]
    saved:.qetl.log.ch.warn;
    `.qetl.log.ch.warn set {[c;m;d] .qt.qtorq.pipeline.warned,:enlist m};
    .qt.qtorq.pipeline.warned:();
    hooks:.qtorq.plant_hooks[{[unused] '"no .stplg.dldir"};enlist `pos];
    r:(hooks[`earlier_days][`pos;2026.10.08;2026.10.08]; hooks[`plant_day][]; hooks[`has_log] 2026.10.08);
    `.qetl.log.ch.warn set saved;
    .qunit.assertEquals[r;(();0Nd;0b);"no earlier days, no day (never the host's clock, #3153), no log"];
    .qunit.assertEquals[count .qt.qtorq.pipeline.warned;3;"each costing a warning"]}

/ #3153: plant_day fell back to the host's .z.D when the plant could not answer,
/ which east of the plant's roll zone is the plant's tomorrow - catch_up then
/ replayed today's log as a missed day, and the subscription replayed it again.
.qt.qtorq.pipeline.test_a_plant_that_cannot_say_its_day_gives_no_day_not_the_hosts_clock:{[t]
    saved:.qetl.log.ch.warn;
    `.qetl.log.ch.warn set {[c;m;d]};
    hooks:.qtorq.plant_hooks[{[unused] '"plant busy"};enlist `pos];
    d:hooks[`plant_day][];
    `.qetl.log.ch.warn set saved;
    .qunit.assertEquals[d;0Nd;"a null day, which the catch-ups refuse to guess past"]};

/ #3153: earlier_days degraded EVERY failure to an empty list, so a missed day's
/ log that could not be read looked like a plant that had nothing - while has_log
/ said the day was there, so catch_up called the job caught up. Only the plant's
/ silence degrades now; a log it names that cannot be read throws.
.qt.qtorq.pipeline.test_a_missed_days_log_that_cannot_be_read_is_an_error_not_an_empty_day:{[t]
    s:([] time:`timestamp$(); sym:`symbol$(); qty:`float$());
    root:.qt.qtorq.pipeline.one_log_root[s;(enlist 2026.10.08D01:00:00;enlist `EURUSD);1b];
    hooks:.qtorq.plant_hooks[.qt.qtorq.pipeline.ask[root;` sv root,`stp1_2026.10.09];enlist `pos];
    .qunit.assertEquals[hooks[`has_log] 2026.10.08;1b;"the day's log is there"];
    .qunit.assertThrows[{[h;unused] h[`earlier_days][enlist `pos;2026.10.08;2026.10.08]}[hooks];::;
        "*recorded 3 columns for pos (time, sym, qty) but its messages hold 2*";
        "reading it fails loudly, for catch_up to report the day lost"]};

/ #3153: a message was named by the first recorded schema whose column TYPES
/ fit it, so two logs whose schemas differ only in the order of same-typed
/ columns (bid and ask swapped by a redeploy) swapped the values silently.
.qt.qtorq.pipeline.test_schemas_that_fit_a_message_but_name_its_columns_differently_are_refused:{[t]
    old:([] time:`timestamp$(); sym:`symbol$(); bid:`float$(); ask:`float$());
    new:([] time:`timestamp$(); sym:`symbol$(); ask:`float$(); bid:`float$());
    msg:(enlist 2026.10.09D12:00:00;enlist `EURUSD;enlist 1.2;enlist 1.1);
    .qunit.assertThrows[.qtorq.name_columns[(old;new);0;];msg;
        "*2 schemas recorded with the day's logs fit this message by type but name its columns differently*";
        "which log wrote it cannot be told, so it is not named"];
    r:.qtorq.name_columns[(old;old);0;msg];
    .qunit.assertEquals[first (r 1)`bid;1.2;"the same schema recorded by two logs is no ambiguity"]};

/ #3324: the process loads only what -job names, so the registry it listed for a wrong -job was empty or held only
/ itself; a bounded worker named by -job loaded and was then told "registered: " and nothing.
.qt.qtorq.pipeline.test_a_name_that_is_no_streaming_job_is_told_where_to_look:{[t]
    .qt.qtorq.pipeline.load_stream_transport[];
    .qunit.assertEquals[.qproc.stream.not_streaming `demo_deals_backfill;
        " - it is a bounded worker; scripts/processes/torq_backfill.q runs it, with -worker";
        "a worker is pointed at the script that runs one"];
    r:.qproc.stream.not_streaming `zz_no_such_job;
    .qunit.assertTrue[r like " - the streaming jobs are: *";"anything else is told the streaming jobs"];
    .qunit.assertTrue[0<count r ss "superbook";"listed from the plan, loaded or not"]}

/ `uqs start --no-lock` (#3484): a pipeline or stream process loads uqf through .qtorq.load_uqf, which applies the
/ start line's -no_lock (and its hex -lock_reason) as it applies -trace; a start without it is locked.
.qt.qtorq.pipeline.test_load_uqf_lifts_the_locks_for_no_lock:{[t]
    run:{[flags] system "(env UQF_ROOT=",(first system "pwd")," ",.qt.support.q_interpreter[],
        " tests/q/run_torq_load_flags.q ",flags," -q < /dev/null 2>&1)"};
    locked:run "";
    lifted:run "-no_lock -lock_reason ",raze string "x"$"for the backfill";
    .qunit.assertTrue[any locked like "LOCKS_LIFTED 0";"locked without the flag: ",-3!locked];
    .qunit.assertTrue[any lifted like "LOCKS_LIFTED 1";"-no_lock lifts them: ",-3!lifted];
    .qunit.assertTrue[any lifted like "LOCK_REASON for the backfill";"with its hex reason decoded"]};

/ --- the plant's roll model (#3551): asked by calling getroll, never by assigning ---

/ New York's table rows around 2026's clock changes, as .tz.t holds them.
.qt.qtorq.pipeline.ny_rows:{[]
    t:([] gmtDateTime:2025.11.02D06:00:00 2026.03.08D07:00:00 2026.11.01D06:00:00; adjustment:-0D05 -0D04 -0D05);
    update localDateTime:gmtDateTime+adjustment from t}
.qt.qtorq.pipeline.ny_at:{[] 2026.03.08D06:59:59 2026.11.01D05:59:59}
.qt.qtorq.pipeline.ny_now:2026.12.15D10:00:00

.qt.qtorq.pipeline.test_the_roll_model_is_the_one_whose_answers_the_plant_gave:{[t]
    r:.qt.qtorq.pipeline.ny_rows[]; at:.qt.qtorq.pipeline.ny_at[]; now:.qt.qtorq.pipeline.ny_now;
    five:.qtorq.roll5[-0D07;r;now] each at;
    six:.qtorq.roll6[-0D07;r] each at;
    .qunit.assertTrue[not five~six;"the two models answer differently just before a clock change"];
    .qunit.assertEquals[.qtorq.roll_model[-0D07;r;now;at;five];5;"TorQ 5's answers"];
    .qunit.assertEquals[.qtorq.roll_model[-0D07;r;now;at;six];6;"TorQ 6's answers"];
    .qunit.assertEquals[.qtorq.roll_model[-0D07;r;now;`timestamp$();`timestamp$()];5;"no clock change to probe: the models agree, the default"]};

.qt.qtorq.pipeline.test_a_plant_whose_getroll_fits_neither_model_is_refused:{[t]
    r:.qt.qtorq.pipeline.ny_rows[]; at:.qt.qtorq.pipeline.ny_at[];
    .qunit.assertThrows[{[r;at;x] .qtorq.roll_model[-0D07;r;.qt.qtorq.pipeline.ny_now;at;at+0D03]}[r;at];::;"*neither TorQ 5's nor TorQ 6's*";"refused, naming the instants"]};

.qt.qtorq.pipeline.test_plant_roll_follows_the_model_the_plants_answers_fit:{[t]
    r:.qt.qtorq.pipeline.ny_rows[]; at:.qt.qtorq.pipeline.ny_at[]; now:.qt.qtorq.pipeline.ny_now;
    ask:{[began;probe;q] (2026.03.09D21:00:00;-0D04 -0D04;began;-0D04 -0D05;-0D07;probe)};
    p6:(at;.qtorq.roll6[-0D07;r] each at;now;r);
    p5:(at;.qtorq.roll5[-0D07;r;now] each at;now;r);
    .qunit.assertEquals[.qtorq.plant_roll ask[2026.03.08D21:00:00.300;p6];2026.03.08D21:00:00;"TorQ 6: the roll ran at 21:00 UTC, the rules' roll"];
    .qunit.assertEquals[.qtorq.plant_roll ask[2026.03.08D22:00:00.300;p5];2026.03.08D22:00:00;"TorQ 5: the roll ran at 22:00 UTC"]};

/ A roll whose local time a spring-forward skips (Santiago's midnight on 2026-09-06, 00:00-01:00 not existing): TorQ 6 converts it with the
/ offset before the change, 04:00 UTC. The offsets at began and a day before name neither 04:00 nor an hour near it, so the plant's log
/ stood for began itself, 0.3 s past the roll.
.qt.qtorq.pipeline.test_a_torq_6_roll_in_the_gap_of_a_spring_forward_is_the_rolls_own_instant:{[t]
    r:update localDateTime:gmtDateTime+adjustment from ([] gmtDateTime:2026.04.05D03:00:00 2026.09.06D04:00:00; adjustment:-0D04 -0D03);
    at:enlist 2026.09.06D03:59:59; now:2026.12.15D10:00:00;
    p6:(at;.qtorq.roll6[0D;r] each at;now;r);
    ask:{[began;probe;q] (2026.09.07D04:00:00;-0D03 -0D03;began;-0D03 -0D04;0D;probe)};
    .qunit.assertEquals[.qtorq.roll6[0D;r;2026.09.06D03:50:00];2026.09.06D04:00:00;"roll6 is the roll the plant ran"];
    .qunit.assertEquals[.qtorq.plant_roll ask[2026.09.06D04:00:00.300;p6];2026.09.06D04:00:00;"the roll, not the log's opening instant"];
    .qunit.assertEquals[.qtorq.plant_roll ask[2026.09.06D05:30:00;p6];2026.09.06D05:30:00;"a log opened long after the roll did begin when it opened"]};

/ A plant that answers the width question: demo_wide has two columns on it (time, sym) where the declaration publishes more.
.qt.qtorq.pipeline.test_a_plant_narrower_than_the_job_publishes_is_refused_naming_the_apply:{[t]
    h:{[q] $[q~"tables[]"; enlist `demo_wide; q like "*count each cols*"; enlist[`demo_wide]!enlist 2; '"unexpected"]};
    pub:.qetl.plant.published;
    `.qetl.plant.published set {[t] ([] time:`timestamp$(); sym:`symbol$(); px:`float$())};
    setenv[`UQF_EXPERIMENTAL_LIVE_SCHEMA;enlist"1"];
    r:.[.qtorq.assert_publishable;(h;`demo_wide);{x}];
    setenv[`UQF_EXPERIMENTAL_LIVE_SCHEMA;enlist"0"];
    `.qetl.plant.published set pub;
    .qunit.assertTrue[r like "*has fewer columns than this job publishes*";"refused, naming the apply"]};

/ With the switch off the check is not made: a stack without live changes has no apply to name.
.qt.qtorq.pipeline.test_the_width_check_is_off_with_the_switch_off:{[t]
    h:{[q] $[q~"tables[]"; enlist `demo_wide; q like "*count each cols*"; enlist[`demo_wide]!enlist 2; '"unexpected"]};
    `.qetl.plant.published set {[t] ([] time:`timestamp$(); sym:`symbol$(); px:`float$())};
    .qunit.assertEquals[.qtorq.assert_publishable[h;`demo_wide];`demo_wide;"accepted as before"]};

/ A live schema change: a message logged after the marker is wider than any shape the plant opened a log with. The marker adds the widened
/ shape as a candidate, so the message is named, not quarantined until the next roll.
.qt.qtorq.pipeline.test_the_marker_adds_a_candidate_a_wider_replayed_message_is_named_by:{[t]
    was:.qtorq.sub_cands;
    `.qtorq.sub_cands set (enlist `pos)!enlist enlist ([] time:`timestamp$(); sym:`symbol$());
    msg:(enlist 2026.11.06D10:00:00;enlist `a;enlist `v);
    before:.[.qtorq.name_columns;(.qtorq.sub_cands`pos;0;msg);{x}];
    .qtorq.job_uqf_schema[`pos;enlist `venue;enlist "s"];
    after:.qtorq.name_columns[.qtorq.sub_cands`pos;0;msg];
    `.qtorq.sub_cands set was;
    .qunit.assertTrue[10h=type before;"before the marker no recorded shape fits it"];
    .qunit.assertEquals[cols after 1;`time`sym`venue;"after it, the widened shape does"]};

/ The job's marker handler is defined at the ROOT, where -11! looks for it: this file is loaded in `\d .qtorq`, and a bare `uqf_schema set` there
/ defined .qtorq.uqf_schema (so a job's catch-up quarantined every row after a marker). A fresh process shows the wiring, not just the function.
.qt.qtorq.pipeline.test_a_job_defines_uqf_schema_at_the_root:{[t]
    f:(first system"mktemp /tmp/pipe_root.XXXXXX"),".q";
    (hsym `$f) 0: ("\\l src/init.q";"\\l src/etl/init.q";"if[not `uqf_schema in key `.; uqf_schema:{[t;nm;ty] ()}]";"\\l scripts/processes/torq_pipeline.q";"-1 string (`uqf_schema in key `.;(get `uqf_schema)~.qtorq.job_uqf_schema);";"exit 0");
    out:@[system;"env ",.qt.support.q_interpreter[]," ",f," -q 2>&1 </dev/null";{enlist x}];
    system"rm -f ",f," ",-2_f;
    .qunit.assertEquals[-2#out;(enlist "1";enlist "1");"the root handler is the job's, replacing the no-op default.q defines in every process first"]};

/ A job that has not been restarted after the plant took a column live is handed wider batches than it was declared with: it takes what it declared,
/ by name (a transform refuses a column it does not know).
.qt.qtorq.pipeline.test_a_wider_live_batch_is_cut_to_the_declared_columns_before_the_handler:{[t]
    tbl:first .qetl.plant.names[];
    cs:cols .qetl.plant.shape tbl;
    wide:flip (cs,`extra_column)!(count[cs]#enlist enlist 1),enlist enlist 1;
    `.qt.qtorq.pipeline.got set ();
    .qtorq.sub_upd[`jobx;{[t;x] `.qt.qtorq.pipeline.got set .qt.qtorq.pipeline.got,enlist cols x};tbl;wide];
    .qunit.assertEquals[.qt.qtorq.pipeline.got;enlist cs;"the handler sees the declared columns only"]};

/ --- findings of the live schema hunt (hunt 1223) ---------------------------------------------------------------------------------------

/ A marker that adds a nested or string column widens the candidate with an EMPTY column (a one-row one made `c,'flip new` throw 'length before the ack).
.qt.qtorq.pipeline.test_the_marker_adds_a_candidate_for_a_nested_column:{[t]
    was:.qtorq.sub_cands;
    `.qtorq.sub_cands set (enlist `pos)!enlist enlist ([] time:`timestamp$(); sym:`symbol$());
    .qtorq.job_uqf_schema[`pos;`ladder`note;"FC"];
    c:last .qtorq.sub_cands`pos;
    `.qtorq.sub_cands set was;
    .qunit.assertEquals[(cols c;count c);(`time`sym`ladder`note;0);"an empty candidate with the columns at the end"];
    msg:(enlist 2026.11.06D10:00:00;enlist `a;enlist 1 2f;enlist "xy");
    .qunit.assertEquals[cols .qtorq.name_columns[enlist c;0;msg] 1;`time`sym`ladder`note;"and a message with a list in the nested column fits it"]};

/ Two adds in one log period: the plant recorded (old; old+A+B), and the messages logged between the adds (old+A) fit neither - the markers
/ must put old+A between them, in the order the plant made the changes.
.qt.qtorq.pipeline.test_two_markers_in_one_log_period_name_the_message_between_them:{[t]
    was:(.qtorq.sub_cands;.qtorq.sub_sch_at);
    old:([] time:`timestamp$(); sym:`symbol$());
    `.qtorq.sub_cands set (enlist `pos)!enlist (old;old,'([] a:`float$(); b:`long$()));
    `.qtorq.sub_sch_at set (enlist `pos)!enlist 0;
    .qtorq.job_uqf_schema[`pos;enlist `a;enlist "f"];
    .qtorq.job_uqf_schema[`pos;enlist `b;enlist "j"];
    .qtorq.job_uqf_schema[`pos;enlist `b;enlist "j"];
    cs:.qtorq.sub_cands`pos;
    r:.[.qtorq.name_columns;(cs;0;(enlist 2026.11.06D10:00:00;enlist `a;enlist 1f));{x}];
    `.qtorq.sub_cands set was 0; `.qtorq.sub_sch_at set was 1;
    .qunit.assertEquals[cols each cs;(`time`sym;`time`sym`a;`time`sym`a`b);"the middle shape is tried before the last, once"];
    .qunit.assertEquals[cols r 1;`time`sym`a;"the message logged between the adds is named"]};

/ A single-row publish logged in atom form (the plant logs (enlist time; atoms...)) is named, as the flip of a replayed log names it.
.qt.qtorq.pipeline.test_a_row_logged_as_atoms_is_named_by_the_type_of_each_value:{[t]
    c:([] time:`timestamp$(); sym:`symbol$(); px:`float$());
    r:.qtorq.name_columns[enlist c;0;(enlist 2026.11.06D10:00:00;`EURUSD;1.1)];
    .qunit.assertEquals[r;(0;flip `time`sym`px!(enlist 2026.11.06D10:00:00;enlist `EURUSD;enlist 1.1));"one row, named"]};

/ A log that holds a marker has wider messages after it than the schema stpmeta recorded when it opened: a catch-up names them with the widened shape.
.qt.qtorq.pipeline.test_log_messages_widen_the_recorded_schema_at_a_marker:{[t]
    p:hsym `$first system"mktemp /tmp/pipe_marker.XXXXXX";
    p set ();
    fh:hopen p;
    tm:2026.11.06D10:00:00;
    fh enlist (`upd;`pos;(enlist tm;enlist `a));
    fh enlist (`uqf_schema;`pos;enlist `venue;enlist "s");
    fh enlist (`upd;`pos;(enlist tm;enlist `b;enlist `v));
    hclose fh;
    sch:(enlist `pos)!enlist ([] time:`timestamp$(); sym:`symbol$());
    root:@[value;`uqf_schema;::];
    got:.qtorq.log_messages[enlist `pos;2026.11.06;0i;p;sch];
    system"rm -f ",1_string p;
    .qunit.assertEquals[cols each got[;4];(`time`sym;`time`sym`venue);"each message named as it was written"];
    .qunit.assertEquals[@[value;`uqf_schema;::];root;"the root handler is put back"];
    .qunit.assertEquals[.qtorq.log_schema;()!();"and the replay's copy of the schema is cleared"]};

/ --- a resubscription across a day roll ---------------------------------------------------

/ f with the job `qtp_job's expected plant day, the gapped set and the log lines captured, all put back after: (result; lines).
.qt.qtorq.pipeline.with_roll_state:{[expected;f]
    hp:.qetl.job.stream.plant_day; hg:.qetl.stream_health.gapped; hb:.qetl.stream_health.batches; hj:.qtorq.sub_job;
    `.qetl.job.stream.plant_day set (enlist `qtp_job)!enlist expected;
    `.qetl.stream_health.gapped set (`symbol$())!();
    `.qtorq.sub_job set `qtp_job;
    lines:.qt.support.captured_log[0b;{[f;u] `.qt.qtorq.pipeline.res set f[::]}[f]];
    r:.qt.qtorq.pipeline.res;
    g:key .qetl.stream_health.gapped;
    `.qetl.job.stream.plant_day set hp; `.qetl.stream_health.gapped set hg; `.qetl.stream_health.batches set hb; `.qtorq.sub_job set hj;
    (r;lines;g)}

.qt.qtorq.pipeline.hooks_on:{[day] `earlier_days`plant_day`has_log!({[t;a;b] 'asked};{[d;u] d}[day];{[d] 1b})}

.qt.qtorq.pipeline.test_a_resubscription_after_the_plant_rolled_marks_the_job_gapped_with_one_error:{[t]
    hooks:.qt.qtorq.pipeline.hooks_on 2026.10.10;
    r:.qt.qtorq.pipeline.with_roll_state[2026.10.08;{[h;u] (.qtorq.sub_check_roll h;.qtorq.sub_check_roll h)}[hooks]];
    errs:r[1] where r[1][;0]=`ERROR;
    .qunit.assertEquals[r 0;11b;"gapped, and still gapped on the next resubscription"];
    .qunit.assertEquals[r 2;enlist `qtp_job;"in the health state"];
    .qunit.assertEquals[count errs;1;"one ERROR, however many tables resubscribe"];
    .qunit.assertTrue[0<count ss[errs[0;2];"2026.10.08 2026.10.09"];"naming the days it missed"];
    .qunit.assertTrue[0<count ss[errs[0;2];"A restart does not bring them back"];"and the remedy: qtp_job has no carry, so no restart recovers it"]};

.qt.qtorq.pipeline.test_a_resubscription_on_the_plants_own_day_asks_for_no_log_and_gaps_nothing:{[t]
    hooks:.qt.qtorq.pipeline.hooks_on 2026.10.10;
    r:.qt.qtorq.pipeline.with_roll_state[2026.10.10;{[h;u] .qtorq.sub_check_roll h}[hooks]];
    .qunit.assertEquals[(r 0;count r 1;count r 2);(0b;0;0);"no gap, nothing logged, and the earlier_days hook (which throws here) was never asked"]};

.qt.qtorq.pipeline.test_a_plant_that_cannot_say_its_day_is_an_error_and_not_a_gap:{[t]
    hooks:.qt.qtorq.pipeline.hooks_on 0Nd;
    r:.qt.qtorq.pipeline.with_roll_state[2026.10.08;{[h;u] .qtorq.sub_check_roll h}[hooks]];
    .qunit.assertEquals[(r 0;count r 2;count r[1] where r[1][;0]=`ERROR);(0b;0;1);"an ERROR, the job not gapped: it goes on as without the check"]};

/ A gapped job's end of day moves nothing a restart reads: no carry snapshot, no carry marker, no day marker.
.qt.qtorq.pipeline.test_a_gapped_job_publishes_no_snapshot_and_moves_no_marker:{[t]
    system "mkdir -p build/test-status"; setenv[`UQF_STATUS_DIR;"build/test-status"];
    hooks:.qt.qtorq.pipeline.hooks_on 2026.10.10;
    p:.qetl.job.stream.carry_marker_path `qtp_job; q:.qetl.job.stream.day_marker_path `qtp_job;
    system "rm -f ",p,"* ",q,"*";
    r:.qt.qtorq.pipeline.with_roll_state[2026.10.08;{[h;u]
        .qtorq.sub_check_roll h;
        (.qetl.job.stream.carry_end_of_day[2026.10.09;`qtp_job];.qetl.job.stream.mark_day_ran[`qtp_job;2026.10.10])}[hooks]];
    .qunit.assertEquals[(r 0;()~key hsym `$p;()~key hsym `$q);(00b;1b;1b);"refused, and no file was written"]};

.qt.qtorq.pipeline.test_a_gapped_job_reads_failing_in_its_health_file_with_the_reason:{[t]
    system "mkdir -p build/test-status"; setenv[`UQF_STATUS_DIR;"build/test-status"];
    hooks:.qt.qtorq.pipeline.hooks_on 2026.10.10;
    r:.qt.qtorq.pipeline.with_roll_state[2026.10.08;{[h;u]
        .qtorq.sub_check_roll h;
        .qetl.stream_health.write[`qtp_job;0b];
        .j.k raze read0 hsym `$.qetl.status.status_dir[],"/stream_health_qtp_job.txt"}[hooks]];
    f:r 0;
    .qunit.assertEquals[(f`failing;0<f`failed);(1b;1b);"failing even though no batch failed since the last beat"];
    .qunit.assertTrue[0<count ss[f`last_error;"A restart does not bring them back"];"with the reason"]};

/ What a job's gap says recovers it, as a real stream process sees it: ONE job loaded, so no bounded twin is known to it.
.qt.qtorq.pipeline.advice_in_a_process_loading_only:{[procname;expr]
    d:first system "mktemp -d";
    (hsym `$d,"/t.q") 0: ("\\l src/init.q";".qetl.load.only:`",string[procname],";";"\\l src/etl/init.q";"-1 ",expr,";";"exit 0");
    out:system "exec ",(first .z.X)," ",d,"/t.q -q </dev/null 2>&1";
    system "command rm -rf ",d;
    $[10h=type out; out; " " sv out]}

.qt.qtorq.pipeline.test_the_remedy_is_the_one_that_recovers_this_job:{[t]
    a:.qt.qtorq.pipeline.advice_in_a_process_loading_only[`posbook1;".qetl.job.stream.gap_advice`posbook"];
    .qunit.assertTrue[0<count ss[a;"Restart the job - its catch-up replays"];"a job with a carry: a restart"];
    a:.qt.qtorq.pipeline.advice_in_a_process_loading_only[`executions1;".qetl.job.stream.gap_advice`executions"];
    .qunit.assertTrue[0<count ss[a;"A restart does not bring them back"];"no carry: a restart is not the remedy"];
    .qunit.assertTrue[0<count ss[a;"`uqs job gaps executions --last 7d`"];"`uqs job gaps` lists the days and what refills them"];
    .qunit.assertTrue[0=count ss[a;"no bounded twin"];"and the job's twin is not said to be missing - it is not loaded in a stream process"]};

/ The same of the bars a restart withheld after the plant's roll: exec_bars has a twin, which its own process does not load.
.qt.qtorq.pipeline.test_a_bars_job_alone_does_not_deny_its_twin:{[t]
    a:.qt.qtorq.pipeline.advice_in_a_process_loading_only[`exec_bars;"{[] n:`exec_bars; ns:.qetl.job.stream.namespace n; .qetl.job.stream.rolling.roll_hooks[n]:enlist {[] 2026.10.09D00:00:00}; (` sv ns,`now) set {[] 2026.10.09D00:01:10}; q:` sv ns,`pending; b:0#get q; q set update bar_start:2026.10.08D23:59:00 from enlist cols[b]!first each value flip b; .qetl.log.ch.warn:{[c;m;f] -1 m}; string .qetl.job.stream.bars.withhold_rolled n}[]"];
    .qunit.assertTrue[0<count ss[a;"`uqs job gaps exec_bars --last 7d` names, if the job has a twin: --from 2026.10.08D23:59:00"];"the command that knows the twin, and the span"];
    .qunit.assertTrue[0=count ss[a;"no bounded twin"];"and no twin is denied"]};

/ A job already gapped is still told of a LATER missed day, once, and its reason names it.
.qt.qtorq.pipeline.test_a_later_unsubscribed_day_is_logged_and_added_to_a_gapped_job:{[t]
    hg:.qetl.stream_health.gapped; hb:.qetl.stream_health.batches; hh:.qetl.job.stream.subscribed_hook; hu:.qetl.job.stream.unsubscribed_days;
    j:`qtp_gap_two;
    `.qetl.stream_health.gapped set (`symbol$())!();
    `.qetl.job.stream.unsubscribed_days set (`symbol$())!();
    `.qetl.job.stream.subscribed_hook set hh,(enlist j)!enlist enlist {[u] 0b};
    lines:.qt.support.captured_log[0b;{
        .qetl.job.stream.gap_unsubscribed[2026.01.05;`qtp_gap_two];
        .qetl.job.stream.gap_unsubscribed[2026.01.05;`qtp_gap_two];
        .qetl.job.stream.gap_unsubscribed[2026.01.20;`qtp_gap_two]}];
    why:raze .qetl.stream_health.gapped j;
    `.qetl.stream_health.gapped set hg; `.qetl.stream_health.batches set hb; `.qetl.job.stream.subscribed_hook set hh; `.qetl.job.stream.unsubscribed_days set hu;
    .qunit.assertEquals[count lines where lines[;0]=`ERROR;2;"one error per missed day, none for a repeat"];
    .qunit.assertTrue[(0<count ss[why;"2026.01.05"]) and 0<count ss[why;"2026.01.20"];"and the reason names both days"]};

/ A started job records this day (torq_stream.q): it is asked over the handle sub_handle names, and is null when the plant does not answer.
.qt.qtorq.pipeline.test_the_plants_day_is_read_over_the_subscription_handle:{[t]
    had:.qtorq.sub_handle;
    `.qtorq.sub_handle set `.qt.qtorq.pipeline.plant_h;
    `.qt.qtorq.pipeline.plant_h set {[q] (`:/nonexistent;`stp1;`:/nonexistent/stp1_2026.10.09)};
    named:.qtorq.sub_read_plant_day `pos`fill;
    `.qt.qtorq.pipeline.plant_h set {[q] '"plant busy"};
    silent:.qtorq.sub_read_plant_day `pos`fill;
    `.qtorq.sub_handle set had;
    .qunit.assertEquals[(named;silent);(2026.10.09;0Nd);"the day of the plant's log directory; null when it cannot say"]};

.qt.qtorq.pipeline.test_an_end_of_day_moves_the_expected_plant_day_on:{[t]
    had:.qetl.job.stream.running; `.qetl.job.stream.running set enlist `order_lifecycle;
    hp:.qetl.job.stream.plant_day; `.qetl.job.stream.plant_day set (enlist `order_lifecycle)!enlist 2026.10.09;
    system "mkdir -p build/test-status"; setenv[`UQF_STATUS_DIR;"build/test-status"];
    .qetl.job.stream.end_of_day 2026.10.09;
    got:.qetl.job.stream.plant_day`order_lifecycle;
    `.qetl.job.stream.running set had; `.qetl.job.stream.plant_day set hp;
    .qunit.assertEquals[got;2026.10.10;"the day after the one that ended"]};

/ --- end of day with a table unsubscribed: the job wired through start, as it runs -------------

/ order_lifecycle started through .qetl.job.stream.start with a transport whose `subscribed` answers `ok` (a boolean): the end of day
/ of 2026.10.09 is run, and what it did: (gapped; the carry marker was moved to that day by the snapshot).
.qt.qtorq.pipeline.eod_through_start:{[ok;with_hook]
    system "mkdir -p build/test-status"; setenv[`UQF_STATUS_DIR;"build/test-status"];
    j:`order_lifecycle; p:.qetl.job.stream.carry_marker_path j;
    system "rm -f ",p,"*";
    had:(.qetl.job.stream.running;.qetl.stream_health.gapped;.qetl.job.stream.subscribed_hook;.qetl.job.stream.plant_day);
    .qetl.job.stream.reset j;
    `.qetl.job.stream.running set `symbol$();
    tr:`connect`publisher`subscribe`timer!({[u] };{[u] {[t;x] count x}};{[tbls;h;replay] };{[n;pd;f] });
    if[with_hook; tr[`subscribed]:{[ok;u] ok}[ok]];
    .qetl.job.stream.start[j;tr];
    .qetl.job.stream.end_of_day 2026.10.09;
    r:(j in key .qetl.stream_health.gapped; 2026.10.09=.qetl.job.stream.last_end_seen j);
    `.qetl.job.stream.running set had 0; `.qetl.stream_health.gapped set had 1; `.qetl.job.stream.subscribed_hook set had 2; `.qetl.job.stream.plant_day set had 3;
    .qetl.job.stream.reset j;
    system "rm -f ",p,"*";
    r}

.qt.qtorq.pipeline.test_a_normal_end_of_day_of_a_started_job_publishes_its_snapshot_and_moves_its_marker:{[t]
    .qunit.assertEquals[.qt.qtorq.pipeline.eod_through_start[1b;1b];(0b;1b);"every table subscribed: not gapped, the snapshot moved the marker to the day that ended"];
    .qunit.assertEquals[.qt.qtorq.pipeline.eod_through_start[0b;0b];(0b;1b);"a transport with no subscribed hook: as before"]};

.qt.qtorq.pipeline.test_an_end_of_day_with_a_table_unsubscribed_gaps_the_started_job_before_its_snapshot:{[t]
    .qunit.assertEquals[.qt.qtorq.pipeline.eod_through_start[0b;1b];(1b;0b);"gapped, and the marker stays where start put it"]};

/ --- one read per log file -----------------------------------------------------------------

/ stp1 loads this before it opens its logs, whose names end in the second: the names of two runs differ however fast it is started again.
.qt.qtorq.pipeline.test_a_plant_opens_its_logs_in_a_later_second_than_it_was_started_in:{[t]
    sec:{[] "j"$`second$.z.p};
    took:{[sec;i] s:sec[]; t0:.z.p; system "l scripts/processes/uqs_fresh_log.q"; (sec[]<>s;(.z.p-t0)<0D00:00:02)}[sec] each til 3;
    .qunit.assertTrue[all raze took;"a new second each time, within two seconds"]};

/ A plant started twice within a second reuses a log's name and lists the file again in stpmeta.
.qt.qtorq.pipeline.test_a_log_file_listed_twice_in_stpmeta_is_read_once:{[t]
    root:.qt.qtorq.pipeline.plant_root[];
    f:` sv root,`stp1_2026.10.08`stpmeta;
    m:get f;
    f set m,update seq:2i from 1#m;
    logs:.qtorq.day_logs[` sv root,`stp1_2026.10.08;`pos`fill];
    .qunit.assertEquals[count logs;count distinct logs`logname;"one row per log file"];
    r:.qtorq.earlier_days[root;`stp1;`pos`fill;2026.10.08;2026.10.09];
    .qunit.assertEquals[(count r;sum (raze r[;1])`qty);(4;sum 5e5 2e5 1e5 3e5);"every message once: no replay per listing"]};

.qt.qtorq.pipeline.test_the_replay_of_a_current_day_reads_each_log_file_once_at_the_largest_count:{[t]
    got:.qtorq.one_read_per_log ((2;`:/a);(5;`:/b);(0Wj;`:/a);(3;`:/b));
    .qunit.assertEquals[got;((0Wj;`:/a);(5;`:/b));"each file once, its largest count (0Wj reads every message), in the order of its first listing"];
    .qunit.assertEquals[.qtorq.one_read_per_log ();();"nothing to read"]};
