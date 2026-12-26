/ test_stream_job.q - the streaming-job contract, and the four jobs' own
/ handlers (.qt.qetl.job.stream).
/ .
/ MOST OF THIS COULD NOT BE WRITTEN BEFORE. Each job's `upd` lived at the
/ root of a scripts/torq_*_etl.q that subscribed to a tickerplant as it
/ loaded, so no test process could load it: the batch handler - the half
/ that decides what goes into the buffers and when rows are published - was
/ the one part of a job nothing ran. Only its transform was reachable.
/ .
/ The publish seam is what changed that. A job calls `publish` in its own
/ namespace; here it is wired to a recorder, so what a job WOULD have sent
/ to the tickerplant is available as data.
/ .
/ Every test that pushes a batch resets the job's state first: these are
/ process globals, and a test that inherits another's buffer passes or fails
/ for reasons that are not its own.


/ --- a recorder, standing in for the tickerplant ---------------------------

.qt.qetl.job.stream.published:([] job:`symbol$(); tbl:`symbol$(); rows:())

.qt.qetl.job.stream.recorder:{[job;t;x]
    `.qt.qetl.job.stream.published upsert (job;t;enlist x);
    count x}

/ Tests here drive every feed's on_timer, and a polling feed with a row_key
/ writes its in-flight marker under the status directory: a suite-local one,
/ never the unset default `/status` a non-root runner cannot create (#1851).
/ The harness puts the variable back after the suite.
.qt.qetl.job.stream.beforeNamespace_isolate_status:{[] setenv[`UQF_STATUS_DIR;"build/test-status-stream-job"];}

.qt.qetl.job.stream.reset:{[]
    `.qt.qetl.job.stream.published set 0#.qt.qetl.job.stream.published;
    .qetl.job.stream.reset each .qetl.job.stream.defined[];
    {.qetl.job.stream.wire[x;.qt.qetl.job.stream.recorder[x]]} each .qetl.job.stream.defined[];
    }

/ The rows of the last publication. The `rows` column holds each batch as
/ ONE cell - a table inside a general column - so reading it back takes an
/ unwrap: without it `exec rows from` hands back a one-element list that
/ looks like a one-row table and quietly answers every count with 1.
.qt.qetl.job.stream.last_rows:{[] first last exec rows from .qt.qetl.job.stream.published}

.qt.qetl.job.stream.d:{[n] 2026.09.17D10:00:00.000000000+(n*0D00:00:01)}

/ --- the contract ---------------------------------------------------------

.qt.qetl.job.stream.test_every_job_is_registered:{[t]
    / Feeds publish on a timer and subscribe to nothing; subscribers are the
    / other half. One contract covers both.
    / .
    / Derived from the files rather than listed (#352): a job is named after
    / its file, so every file in the directory must have registered. The hand
    / list this replaced made every new job an edit here. `except` rather than
    / equality because other suites register test jobs (.qpipe.job.nt_k and
    / friends), and whether they ran first is not what this asks. The other
    / direction is test_every_registered_job_has_a_file, below.
    .qunit.assertEquals[.qt.support.etl_declaration_names["src/etl/streaming"] except .qetl.job.stream.defined[];
        `symbol$();
        "each job file registers itself as it loads"]};

/ The job files whose top-level code - run as the file loads - names another
/ job's namespace. src/etl/init.q loads the directory alphabetically and in
/ no other order, so such a file aborts or depends on its name sorting
/ later. Schemas come from .qetl.plant, which loads first (#731).
/ @param dir a declaration directory
/ @return `file:line text` strings, one per offending line
.qt.qetl.job.stream.peer_reads_at_load:{[dir]
    raze {[dir;nm]
        lines:read0 `$":",dir,"/",string[nm],".q";
        top:where {[l] (0<count l) and not (first l) in " \t/\\"} each lines;
        own:".qpipe.job.",string[nm],".";
        bad:top where {[own;l] (l like "*.qpipe.job.*") and not l like "*",own,"*"}[own] each lines top;
        bad:bad where not {[l] any l like/: ("*.define[[]*";"*.normalize[[]*";"*.audit.watch[[]*")} each lines bad;
        {[nm;i;l] string[nm],".q:",string[1+i],": ",l}[nm]'[bad;lines bad]
      }[dir] each .qt.support.etl_declaration_names dir}

.qt.qetl.job.stream.test_no_job_reads_a_peer_job_at_load:{[t]
    .qunit.assertEquals[.qt.qetl.job.stream.peer_reads_at_load["src/etl/streaming"];();
        "a job's load-time code reads the plant's schemas, never another job's namespace"]};

/ The jobs src/ registered, taken as this file LOADS rather than when a test
/ runs. Every suite loads before any of them runs (.qt.support.load_suites),
/ and test jobs - .qpipe.job.nt_k, regtest_feed and friends - register only inside
/ test bodies, so this is the tree's own set whatever UQF_TEST_ORDER says.
/ A suite that registered a job at load time would land here and fail the
/ test below, which is the right outcome: register fixtures inside a test.
.qt.qetl.job.stream.src_jobs:.qetl.job.stream.defined[]

.qt.qetl.job.stream.test_every_registered_job_has_a_file:{[t]
    / The direction the hand list used to carry and the file-derived check
    / above cannot (#352): a job in the registry with no file. One declared
    / from anywhere but src/etl/streaming/<job>.q is invisible to every check
    / that reads that directory, while still running in the stack.
    .qunit.assertEquals[.qt.qetl.job.stream.src_jobs except .qt.support.etl_declaration_names["src/etl/streaming"];
        `symbol$();
        "every registered job lives in src/etl/streaming/<job>.q, named after its file"]};

.qt.qetl.job.stream.test_a_feed_declares_no_subscription:{[t]
    .qunit.assertEquals[count .qetl.job.stream.def[`fx_feed]`subscribe_to;0;
        "a feed produces rows on a timer rather than reacting to a table"]};

.qt.qetl.job.stream.test_a_subscriber_with_no_handler_is_refused:{[t]
    / It would receive every batch and drop it, and look healthy doing so.
    .qunit.assertError[{.qetl.job.stream.define[`handlerless;x]};
        `procname`subscribe_to`outputs`period`on_timer!(
            `handlerless1;enlist `trades;`symbol$();0D00:00:01;{[] ()});
        "a job that subscribes must say what to do with a batch"]};

.qt.qetl.job.stream.test_the_retired_publishes_key_is_refused_with_its_migration:{[t]
    .qunit.assertThrows[{.qetl.job.stream.define[`sj_old_key;x]};
        `procname`subscribe_to`publishes`period`on_timer!(
            `sjoldkey1;`symbol$();enlist `sj_old_key_out;0D00:00:01;{[] ()});
        "*declares publishes, which is now outputs - rename the key*";
        "the old spelling is refused with the one-way migration, not read as an alias"];
    .qunit.assertFalse[`sj_old_key in .qetl.job.stream.defined[];"and the refused job is not registered"]};

.qt.qetl.job.stream.test_outputs_may_be_empty_or_several_for_a_streaming_job:{[t]
    .qetl.job.stream.define[`sj_out_none;`procname`subscribe_to`outputs`period`on_timer!(
        `sjoutnone1;`symbol$();`symbol$();0D00:00:01;{[] ()})];
    .qetl.job.stream.define[`sj_out_two;`procname`subscribe_to`outputs`period`on_timer!(
        `sjouttwo1;`symbol$();`sj_out_a`sj_out_b;0D00:00:01;{[] ()})];
    r:(count .qetl.job.stream.def[`sj_out_none]`outputs;.qetl.job.stream.def[`sj_out_two]`outputs);
    `.qetl.job.stream.jobs set (`sj_out_none`sj_out_two) _ .qetl.job.stream.jobs;
    `.qetl.job.stream.initial set (`sj_out_none`sj_out_two) _ .qetl.job.stream.initial;
    `.qetl.job.stream.procnames set (`sjoutnone1`sjouttwo1) _ .qetl.job.stream.procnames;
    .qunit.assertEquals[r;(0;`sj_out_a`sj_out_b);"a streaming job keeps its rules: none for a job that keeps its output local, several for one that fans out"]};

.qt.qetl.job.stream.test_a_job_that_does_nothing_is_refused:{[t]
    .qunit.assertError[{.qetl.job.stream.define[`idle;x]};
        `procname`subscribe_to`outputs!(`idle1;`symbol$();`symbol$());
        "a job with neither a handler nor a timer runs nothing at all"]};

/ start_with_all and note are read by uqs's process registry, which is derived
/ from these declarations - so a malformed one is refused here, by name,
/ rather than read later as a registry that quietly disagrees.
.qt.qetl.job.stream.test_an_autostart_that_is_not_a_boolean_is_refused:{[t]
    .qunit.assertThrows[{.qetl.job.stream.define[`badstart;x]};
        `procname`subscribe_to`outputs`period`on_timer`start_with_all!(
            `badstart1;`symbol$();`symbol$();0D00:00:01;{[] ()};`yes);
        "*start_with_all must be a boolean*";
        "start_with_all is a flag, not a word that reads like one"]};

.qt.qetl.job.stream.test_a_note_that_is_not_a_string_is_refused:{[t]
    .qunit.assertThrows[{.qetl.job.stream.define[`badnote;x]};
        `procname`subscribe_to`outputs`period`on_timer`note!(
            `badnote1;`symbol$();`symbol$();0D00:00:01;{[] ()};`why);
        "*note must be a string*";
        "a note is prose for the process table, so a symbol is refused"]};

.qt.qetl.job.stream.test_state_naming_a_variable_the_job_lacks_is_refused:{[t]
    .qunit.assertThrows[{.qetl.job.stream.define[`badstate;x]};
        `procname`subscribe_to`outputs`period`on_timer`state!(
            `badstate1;`symbol$();`symbol$();0D00:00:01;{[] ()};enlist `nosuch);
        "*state names nosuch, which .qpipe.job.badstate does not define*";
        "a declared variable that does not exist would make reset a silent no-op"]};

.qt.qetl.job.stream.test_reset_restores_every_declared_variable_to_its_defined_value:{[t]
    / the identity: whatever a batch left behind, reset gives back what the file defined
    before:.qpipe.job.cross.unpriced;
    `.qpipe.job.cross.unpriced set `EURGBP`GBPJPY;
    `.qpipe.job.cross.crosses set 3#.qpipe.job.cross.crosses;
    .qetl.job.stream.reset `cross;
    .qunit.assertEquals[.qpipe.job.cross.unpriced;before;"a symbol list is back to empty"];
    .qunit.assertEquals[count .qpipe.job.cross.crosses;0;"and a table to zero rows"]};

.qt.qetl.job.stream.test_a_job_without_declared_state_resets_to_a_no_op:{[t]
    .qunit.assertEquals[.qetl.job.stream.reset `fx_feed;`fx_feed;"nothing to restore, and no error"]};

.qt.qetl.job.stream.test_reset_of_an_unregistered_job_is_refused:{[t]
    .qunit.assertThrows[.qetl.job.stream.reset;`no_such_job;"*is not a defined streaming job*";"named, not ignored"]};

.qt.qetl.job.stream.test_a_jobs_namespace_is_derived_from_its_name:{[t]
    .qunit.assertEquals[.qetl.job.stream.namespace `crypto_markout;`.qpipe.job.crypto_markout;
        "a job's namespace is .qpipe.job.<job>, not a second name to keep in step"]};

.qt.qetl.job.stream.test_the_declaration_names_the_namespace_that_holds_the_job:{[t]
    / Not a tautology with the test above: this one checks the derived name
    / is where the implementation actually is.
    .qunit.assertEquals[`on_batch in key .qetl.job.stream.def[`crypto_markout]`ns;1b;
        "the derived namespace holds the job's own handler"]};

.qt.qetl.job.stream.test_a_process_finds_its_job_by_name:{[t]
    / How the generic runner knows which job it is.
    .qunit.assertEquals[.qetl.job.stream.for_procname `crypto_markout1;`crypto_markout;
        "the job that claims a process is found by that process's name"]};

.qt.qetl.job.stream.test_an_unclaimed_process_is_refused_by_name:{[t]
    .qunit.assertThrows[{.qetl.job.stream.for_procname x};`nosuchproc1;"for_procname: no streaming job runs as nosuchproc1 - *";
        "a process no job claims is an error naming it, not a job subscribed to nothing"]};

.qt.qetl.job.stream.test_a_declaration_missing_a_field_is_refused:{[t]
    .qunit.assertThrows[{.qetl.job.stream.define[`incomplete;x]};
        `procname`subscribe_to`outputs!(`incomplete1;enlist `t;`symbol$());"*declares no on_batch*";
        "a job with no on_batch is refused at declaration"]};

.qt.qetl.job.stream.test_half_a_timer_is_refused:{[t]
    / A period with no body is a job whose timer never does anything, and
    / every other test still passes.
    .qunit.assertThrows[{.qetl.job.stream.define[`halftimer;x]};
        `procname`subscribe_to`outputs`on_batch`period!(
            `halftimer1;enlist `t;`symbol$();{[t;x] ()};0D00:00:01);"*a timer is both or neither*";
        "a period without an on_timer is refused"]};

.qt.qetl.job.stream.test_two_jobs_may_not_claim_one_process:{[t]
    .qunit.assertError[{.qetl.job.stream.define[`impostor;x]};
        `procname`subscribe_to`outputs`on_batch!(
            `crypto_markout1;enlist `t;`symbol$();{[t;x] ()});
        "one process runs one job, so a second claim on crypto_markout1 is refused"]};

/ Two job files that picked one name (#2851): q kept the last declaration, and
/ the first job's procname then ran the second job's subscriptions.
.qt.qetl.job.stream.test_a_name_declared_twice_is_refused_by_name:{[t]
    .qt.support.save_stream_jobs[`.qt.qetl.job.stream.dup];
    .qetl.job.stream.define[`sj_twice;`procname`subscribe_to`outputs`on_batch!(`sjtwice1;enlist `executions;`symbol$();{[t;x] ()})];
    r:@[{.qetl.job.stream.define[`sj_twice;`procname`subscribe_to`outputs`on_batch!(`sjtwice2;enlist `market_data;`symbol$();{[t;x] ()})]; ""};
        ::;{[e] e}];
    subs:.qetl.job.stream.def[`sj_twice]`subscribe_to;
    procs:where .qetl.job.stream.procnames=`sj_twice;
    .qt.support.restore_stream_jobs[`.qt.qetl.job.stream.dup];
    .qunit.assertTrue[r like "*sj_twice is already a streaming job, run as sjtwice1*";"the second declaration is refused, naming the job and the process that runs it"];
    .qunit.assertEquals[subs;enlist `executions;"and the first declaration stands"];
    .qunit.assertEquals[procs;enlist `sjtwice1;"with no second procname claiming it"]};

/ A lambda with one parameter too many returns a projection instead of running:
/ an on_batch that never ran was counted as a batch handled (#2856). One too
/ few threw a bare 'rank on every batch. Both are refused at define.
.qt.qetl.job.stream.test_a_handler_taking_the_wrong_number_of_parameters_is_refused:{[t]
    base:`procname`subscribe_to`outputs`on_batch!(`sjarity1;enlist `executions;`symbol$();{[t;x] ()});
    .qunit.assertThrows[{.qetl.job.stream.define[`sj_arity;x]};@[base;`on_batch;:;{[t;x;extra] ()}];
        "*sj_arity's on_batch takes 3 parameter(s) - it must be a function taking (table name; rows)*";"an on_batch of three would never run"];
    .qunit.assertThrows[{.qetl.job.stream.define[`sj_arity;x]};@[base;`on_batch;:;{[x] ()}];
        "*sj_arity's on_batch takes 1 parameter(s)*";"an on_batch of one throws 'rank on every batch"];
    .qunit.assertThrows[{.qetl.job.stream.define[`sj_arity;x]};base,`period`on_timer!(0D00:00:01;{[a;b] ()});
        "*sj_arity's on_timer takes 2 parameter(s) - it must be a niladic function*";"an on_timer of two would never run"];
    .qunit.assertThrows[{.qetl.job.stream.define[`sj_arity;x]};base,`check`on_fail!({[rows;extra] ()};`drop);
        "*sj_arity's check takes 2 parameter(s)*";"a check of two would withhold every row with no failure named"];
    .qunit.assertThrows[{.qetl.job.stream.define[`sj_arity;x]};base,enlist[`on_endofday]!enlist {[a;b] ()};
        "*sj_arity's on_endofday takes 2 parameter(s)*";"an on_endofday of two would never run"];
    .qunit.assertThrows[{.qetl.job.stream.define[`sj_arity;x]};base,enlist[`on_start]!enlist {[a;b] ()};
        "*sj_arity's on_start takes 2 parameter(s)*";"an on_start of two would never run"];
    .qunit.assertThrows[{.qetl.job.stream.define[`sj_arity;x]};base,`replay`on_replayed!(1b;{[a;b] ()});
        "*sj_arity's on_replayed takes 2 parameter(s)*";"an on_replayed of two would never run"];
    .qunit.assertFalse[`sj_arity in .qetl.job.stream.defined[];"and nothing was registered"]};

/ The same mistake under state is refused at define; under carry it was
/ accepted and failed at the first end of day, so no snapshot was written (#2859).
.qt.qetl.job.stream.test_a_carry_naming_a_variable_the_job_lacks_is_refused:{[t]
    .qunit.assertThrows[{.qetl.job.stream.define[`sj_badcarry;x]};
        `procname`subscribe_to`outputs`on_batch`replay`carry!(
            `sjbadcarry1;enlist `executions;enlist `sj_badcarry_open;{[t;x] ()};1b;`state`table!(`nosuchbook;`sj_badcarry_open));
        "*carry's state names nosuchbook, which .qpipe.job.sj_badcarry does not define*";
        "a carried variable that does not exist would fail every end of day's snapshot"];
    .qunit.assertFalse[`sj_badcarry in .qetl.job.stream.defined[];"and the job is not registered"]};

/ The TorQ plant sends end of day only to the handles that subscribed
/ (pubsub.q's allsubhandles): a feed's on_endofday ran under run_stream and
/ never on the plant (#2898), so it is refused where it cannot be delivered.
.qt.qetl.job.stream.test_an_on_endofday_on_a_job_that_subscribes_to_nothing_is_refused:{[t]
    .qunit.assertThrows[{.qetl.job.stream.define[`sj_feed_eod;x]};
        `procname`subscribe_to`outputs`period`on_timer`on_endofday!(
            `sjfeedeod1;`symbol$();`symbol$();0D00:00:01;{[] ()};{[dt] ()});
        "*sj_feed_eod declares on_endofday but subscribes to nothing - the TorQ plant sends end of day only to its subscribers*";
        "a hook the production plant never calls is refused, saying why"];
    .qunit.assertFalse[`sj_feed_eod in .qetl.job.stream.defined[];"and the job is not registered"]};

.qt.qetl.job.stream.test_an_unwired_publish_throws_rather_than_dropping_rows:{[t]
    / The seam's whole point: rows going nowhere must not look like a job
    / with nothing to say.
    .qunit.assertError[{.qetl.job.stream.unwired[`somejob][`t;x]};([] a:enlist 1);
        "publishing before anything wired the job is an error naming it"]};

/ --- the feeds ------------------------------------------------------------

.qt.qetl.job.stream.test_the_fx_feed_publishes_one_quote_per_pair:{[t]
    .qt.qetl.job.stream.reset[];
    .qpipe.job.fx_feed.on_timer[];
    rows:.qt.qetl.job.stream.last_rows[];
    .qunit.assertEquals[(first exec tbl from .qt.qetl.job.stream.published;count first rows);
        (`quote;count .qf.demo.pairs);
        "a tick quotes every pair the demo trades"]};

.qt.qetl.job.stream.test_the_fx_feed_quotes_a_pip_either_side:{[t]
    / The spread is the whole content of a top-of-book tick, and it is the
    / one thing a wrong pip vector would silently break.
    / Compared within a tolerance, not with ~: (mid+pip)-(mid-pip) is not
    / bit-identical to 2*pip for any of these levels, so an exact match here
    / fails on arithmetic rather than on the spread being wrong.
    rows:.qpipe.job.fx_feed.tick_rows .qf.demo.spot;
    .qunit.assertEquals[all 1e-12>abs (rows[2]-rows[1])-(2*.qf.demo.pip);1b;
        "ask minus bid is two pips, pair by pair"]};

.qt.qetl.job.stream.test_the_fx_feed_moves_its_level:{[t]
    .qt.qetl.job.stream.reset[];
    .qpipe.job.fx_feed.on_timer[];
    before:.qpipe.job.fx_feed.spot;
    .qpipe.job.fx_feed.on_timer[];
    .qunit.assertTrue[not before~.qpipe.job.fx_feed.spot;
        "each tick moves the level rather than republishing the same one"]};

/ #2562: the feeds run in separate processes, and each walking its own copy
/ of spot put UQFFX and UQFDEPTH hundreds of bps apart within minutes - a
/ permanent fake arbitrage. They now read one clock-driven level.
.qt.qetl.job.stream.test_the_quote_and_depth_feeds_agree_on_the_mid:{[t]
    .qt.qetl.job.stream.reset[];
    do[1200;.qpipe.job.fx_feed.on_timer[];.qpipe.job.fx_orderbook_feed.on_timer[];.qpipe.job.wide_orderbook_feed.on_timer[]];
    gap:{[a;b] max abs[a-b]%.qf.demo.pip};
    .qunit.assertTrue[0.5>=gap[.qpipe.job.fx_feed.spot;.qpipe.job.fx_orderbook_feed.spot];
        "quote and depth mids are within half a pip after 1200 ticks"];
    .qunit.assertTrue[0.5>=gap[.qpipe.job.fx_feed.spot;.qpipe.job.wide_orderbook_feed.spot];
        "and so is the wide book's"]};

.qt.qetl.job.stream.test_crypto_venues_quote_one_market_per_sym:{[t]
    / #2562: each (venue; sym) walked alone; after 600 ticks BTC-USDC was
    / 61641 on one venue and 62888 on the other, and the combined top of
    / book was crossed.
    .qt.qetl.job.stream.reset[];
    do[600;.qpipe.job.crypto_mock.on_timer[]];
    m:.qpipe.job.crypto_mock.market;
    spread:exec (max[mid]-min mid)%avg mid by sym from m;
    .qunit.assertTrue[all (3*.qpipe.job.crypto_mock.venue_jitter)>=value spread;
        "the venues' mids for a sym sit within the jitter band of each other"];
    touch:.qpipe.job.crypto_mock.touch each m`mid;
    best:select bid:max first each touch, ask:min last each touch by sym from update touch from m;
    .qunit.assertTrue[all exec bid<ask from best;"no venue's bid is at or above another venue's ask"]};

.qt.qetl.job.stream.test_the_depth_feed_quotes_three_levels_a_side:{[t]
    rows:.qpipe.job.fx_orderbook_feed.tick_rows .qf.demo.spot;
    .qunit.assertEquals[distinct count each raze rows 1 3;enlist .qpipe.job.fx_orderbook_feed.n_levels;
        "every pair's bid and ask ladder is n_levels deep"]};

.qt.qetl.job.stream.test_the_depth_feeds_ladders_are_level_zero_first:{[t]
    / book.q and .qf.mkt.cross_book_at both read level 0 as the touch, so a
    / ladder built outwards-in prices every cross off the wrong level.
    rows:.qpipe.job.fx_orderbook_feed.tick_rows .qf.demo.spot;
    bids:first rows 1;
    .qunit.assertEquals[bids~desc bids;1b;"the bid ladder descends from the touch"]};

.qt.qetl.job.stream.test_the_wide_feed_publishes_one_column_per_level:{[t]
    / 1 sym + 11 bids + 11 asks. The vectorize job derives its groups from
    / its own schema, so a mismatch here is a column-count error on insert.
    rows:.qpipe.job.wide_orderbook_feed.tick_rows .qf.demo.spot;
    .qunit.assertEquals[count rows;1+(2*.qpipe.job.wide_orderbook_feed.n_levels);
        "the wide book is published as one column per level per side"]};

.qt.qetl.job.stream.test_the_wide_feed_column_is_as_long_as_the_pair_list:{[t]
    / The transpose that makes this a wide table rather than a nested one.
    rows:.qpipe.job.wide_orderbook_feed.tick_rows .qf.demo.spot;
    .qunit.assertEquals[distinct count each rows;enlist count .qf.demo.pairs;
        "every column carries one value per pair"]};

/ #2886: a two-sided ladder - every bid below the mid, every ask above it,
/ each side stepping away from the mid level by level.
.qt.qetl.job.stream.test_the_wide_feed_puts_bids_below_the_mid_and_asks_above:{[t]
    n:.qpipe.job.wide_orderbook_feed.n_levels;
    rows:.qpipe.job.wide_orderbook_feed.tick_rows .qf.demo.spot;
    bids:rows 1+til n;
    asks:rows 1+n+til n;
    .qunit.assertTrue[all first[bids]<.qf.demo.spot;"level-0 bids are below each pair's mid"];
    .qunit.assertTrue[all first[asks]>.qf.demo.spot;"level-0 asks are above it"];
    .qunit.assertTrue[all raze (1_bids)<-1_bids;"each bid level is below the one before it"];
    .qunit.assertTrue[all raze (1_asks)>-1_asks;"each ask level is above the one before it"]};

.qt.qetl.job.stream.test_a_fill_prices_around_its_pairs_level:{[t]
    / Three pips either way, which is what makes some fills cross the spread
    / and some improve. The level is pinned: any on_timer before this test moves
    / it to the clock's, so the suite in another order would compare with a
    / level the fill was never priced from (#2808).
    keep:.qpipe.job.fx_trades_feed.spot;
    `.qpipe.job.fx_trades_feed.spot set .qf.demo.spot;
    rows:.qpipe.job.fx_trades_feed.fill_rows[0;1;1e6;3;"fx1"];
    `.qpipe.job.fx_trades_feed.spot set keep;
    .qunit.assertEquals[first rows 2;
        (first .qf.demo.spot)+(3%first .qpipe.job.fx_trades_feed.pip_factor);
        "the fill prints its slippage in pips from the pair's own level"]};

/ #2561: fills and orders priced off the fixed starting spot while the
/ quotes moved; after an hour they printed up to hundreds of pips away.
.qt.qetl.job.stream.test_fills_and_orders_price_around_the_quoted_market:{[t]
    .qt.qetl.job.stream.reset[];
    do[2000;.qpipe.job.fx_feed.on_timer[]];
    / three pips of slippage, plus the quote feed's quarter pip of jitter, and a
    / little for the level moving with the clock between the quote and the fill:
    / each fill is compared with a quote taken just before it, not with the last
    / of the 2000, which a slow interpreter may have quoted many seconds earlier.
    near:{[px;s] i:.qf.demo.pairs?first s; (3.5*.qf.demo.pip i)>=abs first[px]-.qpipe.job.fx_feed.spot i};
    do[50;
        .qpipe.job.fx_feed.on_timer[];
        .qpipe.job.fx_trades_feed.on_timer[];
        r:.qt.qetl.job.stream.last_rows[];
        .qunit.assertTrue[near[r 2;r 0];"a fill prints within its slippage of the quoted mid"];
        .qpipe.job.fx_feed.on_timer[];
        .qpipe.job.fx_orders_feed.on_timer[];
        r:.qt.qetl.job.stream.last_rows[];
        .qunit.assertTrue[near[r 6;r 1];"and so does an order"]]};

.qt.qetl.job.stream.test_a_fill_is_published_as_one_element_vectors:{[t]
    / .u.upd counts rows from column lengths, so an atom column here is a
    / length error on insert - the vendored feed.q's own convention.
    rows:.qpipe.job.fx_trades_feed.fill_rows[0;1;1e6;0;"fx1"];
    .qunit.assertEquals[distinct count each rows;enlist 1;
        "every column of a fill is a one-element vector, never an atom"]};

/ #2887: the feed's side is +1 buy / -1 sell, its contract with executions,
/ and a feed that only bought would make every demo position only grow. Over
/ 64 ticks both appear (all one side by chance: 2^-63).
.qt.qetl.job.stream.test_the_trades_feed_produces_both_sides:{[t]
    .qt.qetl.job.stream.reset[];
    do[64;.qpipe.job.fx_trades_feed.on_timer[]];
    sides:raze {first[x] 1} each exec rows from .qt.qetl.job.stream.published;
    .qunit.assertEquals[asc distinct sides;-1 1;"buys and sells, and no other side"]};

.qt.qetl.job.stream.test_the_trades_feed_publishes_one_fill_a_tick:{[t]
    .qt.qetl.job.stream.reset[];
    .qpipe.job.fx_trades_feed.on_timer[];
    .qunit.assertEquals[(count .qt.qetl.job.stream.published;first exec tbl from .qt.qetl.job.stream.published);(1;`trades);
        "a tick publishes exactly one fill, onto trades"]};

/ --- the publisher invariants, over every feed --------------------------

/ Three rules govern every batch that reaches a tickerplant, and they are
/ restated in five file headers and enforced by no gate:
/ .
/   1. the PLANT stamps `time`; a publisher must not send one
/   2. keyed tables are refused - a plant appends
/   3. the row count comes from column length, so every column is a LIST
/ .
/ Both plants guard all three at RUNTIME. But a feed's timer body only
/ runs under a live plant, which is the least-covered path in the tree -
/ the .qtorq column-list regression sat undetected for exactly that
/ reason, and would have failed all four FX feeds on every tick.
/ .
/ So fire each feed's own on_timer against the recorder and check what it
/ WOULD have published. Two tests already did this, one feed at a time
/ (fx_trades_feed and crypto_mock); six feeds exist. Enumerating is the
/ same correction #267 made to the schema gate: a rule that applies to a
/ class should not be checked one instance at a time.

/ Every registered job that publishes on a timer.
.qt.qetl.job.stream.feeds:{[] .qetl.job.stream.defined[] where
    {[j] d:.qetl.job.stream.def j; (`period in key d) and count d`outputs} each .qetl.job.stream.defined[]}

/ Invariant 3, plus the length agreement it exists to protect: a batch's
/ row count comes from its first column, so a column of a different
/ length silently truncates or overruns.
.qt.qetl.job.stream.columns_are_lists:{[batch]
    cs:$[98h=type batch; value flip batch; batch];
    $[not all 0<=type each cs; "a column is an ATOM - a one-row batch then reads as a one-COLUMN batch";
      1<count distinct count each cs; "columns are not all the same length, so the row count depends on which one is read first";
      ""]}

.qt.qetl.job.stream.test_every_feed_publishes_columns_that_are_lists:{[t]
    / Invariant 3, the one that actually bites: `enlist` omitted from a row
    / builder is invisible until a plant takes the row count from it.
    `.qt.qetl.job.stream.bad set ();
    {[job]
        .qt.qetl.job.stream.reset[];
        (.qetl.job.stream.def[job]`on_timer)[];
        {[job;cell]
            problem:.qt.qetl.job.stream.columns_are_lists[cell];
            if[count problem; `.qt.qetl.job.stream.bad set .qt.qetl.job.stream.bad,enlist string[job],": ",problem]
          }[job] each first each exec rows from .qt.qetl.job.stream.published
      } each .qt.qetl.job.stream.feeds[];
    .qunit.assertEquals[.qt.qetl.job.stream.bad;();"every feed publishes column vectors of equal length"]};

.qt.qetl.job.stream.test_no_feed_sends_its_own_time:{[t]
    / Invariant 1. Both plants now STRIP a publisher's `time` rather than
    / refusing it (#266), so a feed that sends one is silently corrected
    / and would never be caught at runtime. That makes this the invariant
    / with the least live protection, not the most.
    `.qt.qetl.job.stream.bad set ();
    {[job]
        .qt.qetl.job.stream.reset[];
        (.qetl.job.stream.def[job]`on_timer)[];
        {[job;cell]
            / Nested, not `and`: q's `and` does not short-circuit, so the
            / one-line spelling evaluates `cols` on a list-of-columns
            / batch and throws `type`. The same trap this suite's own
            / subject hit in .qetl.tick.publish.
            if[$[98h<>type cell; 0b; `time in cols cell];
                `.qt.qetl.job.stream.bad set .qt.qetl.job.stream.bad,enlist string[job]," sends its own `time`"]
          }[job] each first each exec rows from .qt.qetl.job.stream.published
      } each .qt.qetl.job.stream.feeds[];
    .qunit.assertEquals[.qt.qetl.job.stream.bad;();
        "no feed sends `time` - the plant stamps it, and a source's own event time belongs in a column named for what it is"]};

.qt.qetl.job.stream.test_no_feed_publishes_a_keyed_table:{[t]
    / Invariant 2. A plant appends; upserting by key drops the ticks that
    / make a log a log.
    `.qt.qetl.job.stream.bad set ();
    {[job]
        .qt.qetl.job.stream.reset[];
        (.qetl.job.stream.def[job]`on_timer)[];
        {[job;cell]
            if[99h=type cell; `.qt.qetl.job.stream.bad set .qt.qetl.job.stream.bad,enlist string[job]," published a keyed table"]
          }[job] each first each exec rows from .qt.qetl.job.stream.published
      } each .qt.qetl.job.stream.feeds[];
    .qunit.assertEquals[.qt.qetl.job.stream.bad;();"no feed publishes a keyed table"]};

.qt.qetl.job.stream.test_the_invariant_check_catches_an_atom_column:{[t]
    / The check must fail on the shape it exists for, or it is decoration.
    .qunit.assertEquals[.qt.qetl.job.stream.columns_are_lists[(enlist `EURUSD;enlist 1.085)];"";
        "one-element vectors are fine"];
    .qunit.assertTrue[0<count .qt.qetl.job.stream.columns_are_lists (`EURUSD;1.085);
        "bare atoms are caught"];
    .qunit.assertTrue[0<count .qt.qetl.job.stream.columns_are_lists (enlist `EURUSD;1.085 1.086);
        "and so are columns of unequal length"]};

.qt.qetl.job.stream.test_every_feed_is_covered_by_these_checks:{[t]
    / feeds[] is derived, so a new feed is covered the day it registers -
    / but only if it publishes on its timer. This pins the count so that a
    / feed which quietly stops publishing is noticed.
    .qunit.assertTrue[4<count .qt.qetl.job.stream.feeds[];
        "the FX feeds, the trades feed and the crypto mock all publish on a timer"]};

.qt.qetl.job.stream.bad:()

/ --- markout --------------------------------------------------------------
/ The job's own scoring is held in test_crypto_markout.q; these are the two
/ properties of the stream runner it shows.

.qt.qetl.job.stream.markout_inputs:{[]
    t0:.qt.qetl.job.stream.d[0];
    sym:`$"BTC-USDT";
    / a venue-clock book a second before the fill (t0 reads strictly before it) and a closing one past the furthest horizon, so the reference covers both
    .qpipe.job.crypto_markout.on_batch[`market_data;([] time:2#t0; source_time:(t0-0D00:00:01),t0+0D00:00:11; sym:2#sym; venue:2#`a; market:2#`crypto;
        bid_prices:2#enlist enlist 62000f; bid_sizes:2#enlist enlist 1f; ask_prices:2#enlist enlist 62010f; ask_sizes:2#enlist enlist 1f; clock:2#`venue; bid:2#62000f; ask:2#62010f; rid:2#0N)];
    .qpipe.job.crypto_markout.on_batch[`executions;([] time:enlist t0; source_time:enlist t0; sym:enlist sym; venue:enlist `a; side:enlist 1;
        size:enlist 0.5; price:enlist 62000f; fee:enlist 0f; fee_ccy:enlist `USDT; fill_id:enlist "f1"; book:enlist `; product:enlist `; clock:enlist `venue)]}

.qt.qetl.job.stream.test_markout_publishes_the_markout_table:{[t]
    .qt.qetl.job.stream.reset[];
    .qt.qetl.job.stream.markout_inputs[];
    .qpipe.job.crypto_markout.score_ready[.qt.qetl.job.stream.d[20]];
    .qunit.assertEquals[first exec tbl from .qt.qetl.job.stream.published;`crypto_markout;
        "the rows are published onto the table the job declares"]};

.qt.qetl.job.stream.test_markout_keeps_the_batch_when_publishing_throws:{[t]
    / At-least-once. The runner's timer swallows a publish failure, so a
    / drain-before-publish ordering would lose the batch silently - which is
    / why score_ready evicts only after the publish returns.
    .qt.qetl.job.stream.reset[];
    .qetl.job.stream.wire[`crypto_markout;{[t;x] '"tickerplant is down"}];
    .qt.qetl.job.stream.markout_inputs[];
    @[{.qpipe.job.crypto_markout.score_ready x};.qt.qetl.job.stream.d[20];{x}];
    .qunit.assertEquals[count .qpipe.job.crypto_markout.pending;1;
        "a failed publish leaves the fill buffered for the next tick"]};

/ --- cross ----------------------------------------------------------------

.qt.qetl.job.stream.quote_row:{[ts;sym;bid;ask]
    ([] time:enlist ts; sym:enlist sym;
        bid_prices:enlist enlist bid; bid_sizes:enlist enlist 5e6;
        ask_prices:enlist enlist ask; ask_sizes:enlist enlist 5e6)}

.qt.qetl.job.stream.test_cross_keeps_the_newest_quote_of_each_sym:{[t]
    .qt.qetl.job.stream.reset[];
    .qpipe.job.cross.on_batch[`fx_orderbook;.qt.qetl.job.stream.quote_row[.qt.qetl.job.stream.d[0];`GBPUSD;1.3;1.3002]];
    .qpipe.job.cross.on_batch[`fx_orderbook;.qt.qetl.job.stream.quote_row[.qt.qetl.job.stream.d[1];`GBPUSD;1.4;1.4002]];
    .qunit.assertEquals[count .qpipe.job.cross.latest;1;"one row per sym, however many quotes arrived"]};

/ #3341 (GROWTH3-2): cross1 kept a full mirror of fx_orderbook nothing read, and every repriced cross, forever.
.qt.qetl.job.stream.test_cross_keeps_no_mirror_and_caps_its_crosses:{[t]
    .qt.qetl.job.stream.reset[];
    keep:.qpipe.job.cross.max_crosses;
    .qpipe.job.cross.max_crosses:2;
    .qpipe.job.cross.take (.qt.qetl.job.stream.quote_row[.qt.qetl.job.stream.d[0];`GBPUSD;1.3;1.3002]),.qt.qetl.job.stream.quote_row[.qt.qetl.job.stream.d[0];`USDJPY;150f;150.02];
    .qpipe.job.cross.reprice each .qt.qetl.job.stream.d 1 2 3;
    n:count .qpipe.job.cross.crosses; last_at:last .qpipe.job.cross.crosses`time;
    .qpipe.job.cross.max_crosses:keep;
    .qunit.assertEquals[(n;last_at);(2;.qt.qetl.job.stream.d 3);"three reprices, the newest two kept"];
    .qunit.assertFalse[`fx_orderbook in key `.qpipe.job.cross;"and no mirror of fx_orderbook"]};

.qt.qetl.job.stream.test_cross_reprices_a_pair_it_can_chain:{[t]
    / GBPUSD and USDJPY quoted -> GBPJPY is buildable; the other two
    / declared crosses are not, and are left out rather than published null.
    .qt.qetl.job.stream.reset[];
    .qpipe.job.cross.on_batch[`fx_orderbook;.qt.qetl.job.stream.quote_row[.qt.qetl.job.stream.d[0];`GBPUSD;1.3;1.3002]];
    .qpipe.job.cross.on_batch[`fx_orderbook;.qt.qetl.job.stream.quote_row[.qt.qetl.job.stream.d[0];`USDJPY;150f;150.02]];
    out:.qpipe.job.cross.reprice[.qt.qetl.job.stream.d[1]];
    .qunit.assertEquals[out`sym;enlist `GBPJPY;
        "only the cross whose legs are quoted comes out"]};

/ #3102 item 30: the reprice reads each leg's latest quote at or before as_of without sorting the
/ mirror - in arrival order, and when a late row steps the mirror's time back.
.qt.qetl.job.stream.test_cross_reprice_prices_from_the_latest_quote_per_leg_whatever_the_arrival_order:{[t]
    q:.qt.qetl.job.stream.quote_row;
    d:.qt.qetl.job.stream.d;
    jpy:q[d 0;`USDJPY;150f;150.02];
    in_order:(q[d 0;`GBPUSD;1.3;1.3002]),(q[d 1;`GBPUSD;1.4;1.4002]),jpy,q[d 5;`GBPUSD;9f;9.1];
    late:(q[d 1;`GBPUSD;1.4;1.4002]),jpy,(q[d 0;`GBPUSD;1.3;1.3002]);
    a:.qpipe.job.cross.reprice_crosses[in_order;d 2];
    b:.qpipe.job.cross.reprice_crosses[late;d 2];
    .qunit.assertEquals[a`bid;enlist 1.4*150f;"the newest quote at or before as_of prices the leg, not a later one"];
    .qunit.assertEquals[a`ask;enlist 1.4002*150.02;"and the ask likewise"];
    .qunit.assertEquals[b;a;"a mirror whose time steps back is priced the same"]};

/ Every log line `f` writes under `id`, as (level;text;fields), through a
/ recorder put in place of .qetl.log.line - the one function warn/dbg/info
/ all call - and the real one restored even when `f` throws. Filtered by id
/ because the transform `f` calls logs lines of its own.
.qt.qetl.job.stream.logged:{[id;f]
    keep:.qetl.log.line; `.qt.qetl.job.stream.lines set ();
    .qetl.log.line:{[level;channel;text;fields] .qt.qetl.job.stream.lines,:enlist ($[`job in key fields; fields`job; `];level;text;fields)};
    r:@[f;::;{x}]; .qetl.log.line:keep;
    if[10h=type r; 'r];
    / The job is a FIELD, not the category (#2279): select a job's lines by it.
    1_/:.qt.qetl.job.stream.lines where id=first each .qt.qetl.job.stream.lines}

.qt.qetl.job.stream.test_cross_warns_once_per_change_in_the_unpriced_pairs:{[t]
    / Only GBPUSD is quoted, so every cross is unpriced. The first reprice
    / warns; the same set again is DEBUG - at INFO or WARNING it repeated on every
    / batch. Quoting USDJPY prices GBPJPY, which is logged as priced again,
    / and the smaller unpriced set warns afresh.
    / The mirror is fed directly (take): on_batch reprices on its own, which would
    / spend the first warning before it could be observed.
    .qt.qetl.job.stream.reset[];
    .qpipe.job.cross.take .qt.qetl.job.stream.quote_row[.qt.qetl.job.stream.d[0];`GBPUSD;1.3;1.3002];
    first_lines:.qt.qetl.job.stream.logged[`cross;{.qpipe.job.cross.reprice .qt.qetl.job.stream.d 1}];
    again:.qt.qetl.job.stream.logged[`cross;{.qpipe.job.cross.reprice .qt.qetl.job.stream.d 1}];
    .qpipe.job.cross.take .qt.qetl.job.stream.quote_row[.qt.qetl.job.stream.d[0];`USDJPY;150f;150.02];
    fixed:.qt.qetl.job.stream.logged[`cross;{.qpipe.job.cross.reprice .qt.qetl.job.stream.d 1}];
    .qunit.assertEquals[first_lines[;0];enlist `WARNING;"a newly unpriced set warns"];
    .qunit.assertEquals[again[;0];enlist `DEBUG;"the same set again is only DEBUG"];
    .qunit.assertEquals[fixed[;0 1];((`WARNING;"pairs could not be priced");(`INFO;"pairs priced again"));
        "a smaller set warns, and the recovered pair is named"];
    .qunit.assertEquals[(last fixed)[2]`pairs;enlist `GBPJPY;"GBPJPY is the pair priced again"]};

/ X10: a leg whose latest quote is older than max_age at the reprice does not price a cross as if it were current.
.qt.qetl.job.stream.test_cross_does_not_price_from_a_stale_leg:{[t]
    .qt.qetl.job.stream.reset[];
    .qpipe.job.cross.take .qt.qetl.job.stream.quote_row[.qt.qetl.job.stream.d[0];`GBPUSD;1.3;1.3002];
    .qpipe.job.cross.take .qt.qetl.job.stream.quote_row[.qt.qetl.job.stream.d[0];`USDJPY;150f;150.02];
    fresh:.qpipe.job.cross.reprice .qt.qetl.job.stream.d[0]+.qpipe.job.cross.max_age;
    stale:.qpipe.job.cross.reprice .qt.qetl.job.stream.d[0]+.qpipe.job.cross.max_age+0D00:00:01;
    .qunit.assertEquals[(count fresh;count stale);(1;0);"priced at the age limit, not a second past it"]};

.qt.qetl.job.stream.test_cross_accumulates_rather_than_publishing:{[t]
    / cross1 declares no published table: its output is process-local, and
    / a test that saw rows on the recorder would mean the job had started
    / publishing without declaring it.
    .qt.qetl.job.stream.reset[];
    .qpipe.job.cross.on_batch[`fx_orderbook;.qt.qetl.job.stream.quote_row[.z.p;`GBPUSD;1.3;1.3002]];
    .qpipe.job.cross.on_batch[`fx_orderbook;.qt.qetl.job.stream.quote_row[.z.p;`USDJPY;150f;150.02]];
    .qunit.assertEquals[(0<count .qpipe.job.cross.crosses;count .qt.qetl.job.stream.published);(1b;0);
        "the crosses stay in the process and nothing is published"]};

.qt.qetl.job.stream.test_cross_ignores_a_table_it_did_not_subscribe_to:{[t]
    .qt.qetl.job.stream.reset[];
    .qpipe.job.cross.on_batch[`trades;([] time:enlist .qt.qetl.job.stream.d 0; sym:enlist `EURUSD)];
    .qunit.assertEquals[count .qpipe.job.cross.latest;0;"a batch from another table is ignored"]};

.qt.qetl.job.stream.test_cross_pairs_are_none_of_the_directly_quoted_pairs:{[t]
    / #1366. .qf.mkt.cross_book_at prices a directly quoted pair as ONE leg, so a
    / cross_pairs entry that .qf.demo.pairs also quotes just echoes the direct
    / quote instead of chaining through USD. EURJPY was exactly that.
    .qunit.assertEquals[.qpipe.job.cross.cross_pairs inter .qf.demo.pairs;`symbol$();
        "no cross pair is also quoted directly by the synthetic feed"];
    .qunit.assertEquals[.qpipe.job.cross.cross_pairs;`GBPJPY`EURGBP`AUDJPY;
        "the three genuine crosses survive the derivation"]};

/ --- posbook --------------------------------------------------------------

/ posbook reads the two normalizers' outputs, as the plant delivers them:
/ an executions row and a market_data row, `time` stamped in front.
.qt.qetl.job.stream.an_execution:{[ts;s;side;price;size]
    ([] time:enlist ts; source_time:enlist ts; sym:enlist s; venue:enlist `fx; side:enlist side;
        size:enlist size; price:enlist price; fee:enlist 0f; fee_ccy:enlist `; fill_id:enlist "")}

/ A one-level book whose touch IS `mid` on both sides, so its level-0 mid is
/ exactly `mid` rather than a float sum's nearest neighbour.
.qt.qetl.job.stream.a_book:{[s;mid] ([] time:enlist .qt.qetl.job.stream.d 0; sym:enlist s; venue:enlist `UQFFX; market:enlist `fx; source_time:enlist .qt.qetl.job.stream.d 0;
    bid_prices:enlist enlist mid; bid_sizes:enlist enlist 1e6;
    ask_prices:enlist enlist mid; ask_sizes:enlist enlist 1e6)}

/ The mid posbook would mark a fill at the far future with: the newest book's.
.qt.qetl.job.stream.pb_latest_mid:{[s] first .qpipe.job.posbook.fx_marks[.qpipe.job.posbook.mid_history;([] time:enlist 2100.01.01D00:00:00; sym:enlist s)]}

.qt.qetl.job.stream.test_posbook_fx_marks_ignores_a_null_time_mid_row:{[t]
    / A mid_history row with a null source_time must not become the mark for a fill
    / that precedes every timed row: the fill gets a null mark (fill-price fallback) (#1251).
    / from an empty history, not whatever the suite's earlier tests left in it (#3270)
    hist:.qetl.enrich.add[@[.qpipe.job.posbook.mid_history;`rows;0#];([] sym:3#`EURUSD; source_time:(0Np;2026.09.17D12:00:10;2026.09.17D12:00:20); mid:1.30 1.20 1.25)];
    fl:([] time:2026.09.17D12:00:05 2026.09.17D12:00:15; sym:2#`EURUSD);
    .qunit.assertEquals[.qpipe.job.posbook.fx_marks[hist;fl];0n,1.2;"the early fill is unmarked, not marked to the null-time 1.30"]};

.qt.qetl.job.stream.test_posbook_marks_a_fill_against_the_last_mid:{[t]
    .qt.qetl.job.stream.reset[];
    .qpipe.job.posbook.on_batch[`market_data;.qt.qetl.job.stream.a_book[`EURUSD;1.104]];
    .qpipe.job.posbook.on_batch[`executions;.qt.qetl.job.stream.an_execution[.qt.qetl.job.stream.d[0];`EURUSD;1;1.1;1e6]];
    out:.qt.qetl.job.stream.last_rows[];
    .qunit.assertEquals[out[`mark_price];enlist 1.104;
        "the fill is marked to the last mid seen for its sym"]};

.qt.qetl.job.stream.test_posbook_carries_the_book_between_batches:{[t]
    / The book is process state rebuilt from each batch's output - the one
    / thing a transform test cannot check, because the transform is pure.
    .qt.qetl.job.stream.reset[];
    .qpipe.job.posbook.on_batch[`executions;.qt.qetl.job.stream.an_execution[.qt.qetl.job.stream.d[0];`EURUSD;1;1.1;1e6]];
    .qpipe.job.posbook.on_batch[`executions;.qt.qetl.job.stream.an_execution[.qt.qetl.job.stream.d[1];`EURUSD;-1;1.105;4e5]];
    .qunit.assertEquals[exec qty from 0!.qpipe.job.posbook.book;enlist 6e5;
        "the second batch applies to the book the first one left"]};

.qt.qetl.job.stream.test_posbook_publishes_one_row_per_fill:{[t]
    .qt.qetl.job.stream.reset[];
    .qpipe.job.posbook.on_batch[`executions;.qt.qetl.job.stream.an_execution[.qt.qetl.job.stream.d[0];`EURUSD;1;1.1;1e6],.qt.qetl.job.stream.an_execution[.qt.qetl.job.stream.d[1];`USDJPY;-1;150f;1e6]];
    .qunit.assertEquals[count .qt.qetl.job.stream.last_rows[];2;
        "every fill in the batch produces a position row"]};

/ #2565: one unapplicable fill threw out the whole batch, good fills too.
.qt.qetl.job.stream.test_posbook_drops_a_bad_fill_and_keeps_the_rest:{[t]
    .qt.qetl.job.stream.reset[];
    saved:.qetl.log.ch.warn;
    `.qetl.log.ch.warn set {[channel;text;fields] `.qt.qetl.job.stream.pb_warned set (channel;text;fields);};
    ex:.qt.qetl.job.stream.an_execution;
    b:ex[.qt.qetl.job.stream.d 0;`EURUSD;1;1.1;1e6],ex[.qt.qetl.job.stream.d 1;`EURUSD;1;0n;1e6],ex[.qt.qetl.job.stream.d 2;`GBPUSD;-1;1.27;1e6];
    r:@[{.qpipe.job.posbook.on_batch[`executions;x]; 1b};b;{[saved;e] `.qetl.log.ch.warn set saved; 'e}[saved]];
    `.qetl.log.ch.warn set saved;
    .qunit.assertEquals[r;1b;"a null-priced fill does not throw the batch away"];
    .qunit.assertEquals[(.qt.qetl.job.stream.pb_warned 2)`fills;1j;"it is dropped and counted"];
    .qunit.assertEquals[exec qty from 0!.qpipe.job.posbook.book;1e6 -1e6;"and both good fills are in the book"]};

/ #2884: a negative size would apply as the opposite side (#2533), so posbook
/ drops it as fx_positions does, and keeps the good fill beside it.
.qt.qetl.job.stream.test_posbook_drops_a_negative_size_fill:{[t]
    .qt.qetl.job.stream.reset[];
    saved:.qetl.log.ch.warn;
    `.qetl.log.ch.warn set {[channel;text;fields] `.qt.qetl.job.stream.pb_warned set (channel;text;fields);};
    ex:.qt.qetl.job.stream.an_execution;
    b:ex[.qt.qetl.job.stream.d 0;`EURUSD;1;1.1;1e6],ex[.qt.qetl.job.stream.d 1;`EURUSD;1;1.105;-4e5];
    r:@[{.qpipe.job.posbook.on_batch[`executions;x]; 1b};b;{[saved;e] `.qetl.log.ch.warn set saved; 'e}[saved]];
    `.qetl.log.ch.warn set saved;
    .qunit.assertEquals[r;1b;"a negative-size fill does not throw the batch away"];
    .qunit.assertEquals[(.qt.qetl.job.stream.pb_warned 2)`fills;1j;"it is dropped and counted"];
    .qunit.assertEquals[exec qty from 0!.qpipe.job.posbook.book;enlist 1e6;"and only the good buy is in the book"]};

.qt.qetl.job.stream.test_posbook_publishes_nothing_for_a_book:{[t]
    .qt.qetl.job.stream.reset[];
    .qpipe.job.posbook.on_batch[`market_data;.qt.qetl.job.stream.a_book[`EURUSD;1.1001]];
    .qunit.assertEquals[count .qt.qetl.job.stream.published;0;
        "a book only refreshes the mid cache, it is not a publication"]};

.qt.qetl.job.stream.test_posbook_keeps_its_mid_when_a_source_withdraws_its_book:{[t]
    / An empty side is market_data's withdrawal. It has no mid, and marking
    / at 0n would turn every later position's P&L null.
    .qt.qetl.job.stream.reset[];
    .qpipe.job.posbook.on_batch[`market_data;.qt.qetl.job.stream.a_book[`EURUSD;1.104]];
    .qpipe.job.posbook.on_batch[`market_data;update bid_prices:enlist `float$(), bid_sizes:enlist `float$() from .qt.qetl.job.stream.a_book[`EURUSD;1.2]];
    .qunit.assertEquals[.qt.qetl.job.stream.pb_latest_mid`EURUSD;1.104;
        "the withdrawn book leaves the last real mid in place"]};

/ --- posbook marks AS OF the fill's own time (#1229) -----------------------

/ A book for sym s stamped at ts with a one-point touch at mid.
.qt.qetl.job.stream.pb_book_at:{[ts;s;mid] update source_time:ts, time:ts from .qt.qetl.job.stream.a_book[s;mid]}

/ A fill stamped (source_time) at ts, priced at px - far from any mid below.
.qt.qetl.job.stream.pb_fill_at:{[ts;s;px] .qt.qetl.job.stream.an_execution[ts;s;1;px;1e6]}

.qt.qetl.job.stream.test_posbook_marks_a_fill_to_the_mid_as_of_its_time_not_a_later_book:{[t]
    / Books at 12:00:00 (1.10) and 12:00:10 (1.20), a fill at 12:00:05
    / delivered after both: marked 1.10, never 1.20.
    .qt.qetl.job.stream.reset[];
    t0:2026.09.17D12:00:00;
    .qpipe.job.posbook.on_batch[`market_data;.qt.qetl.job.stream.pb_book_at[t0;`EURUSD;1.10]];
    .qpipe.job.posbook.on_batch[`market_data;.qt.qetl.job.stream.pb_book_at[t0+0D00:00:10;`EURUSD;1.20]];
    .qpipe.job.posbook.on_batch[`executions;.qt.qetl.job.stream.pb_fill_at[t0+0D00:00:05;`EURUSD;1.15]];
    .qunit.assertEquals[.qt.qetl.job.stream.last_rows[]`mark_price;enlist 1.10;"the mid prevailing at 12:00:05"]};

.qt.qetl.job.stream.test_posbook_a_fill_exactly_at_a_books_time_takes_that_book:{[t]
    .qt.qetl.job.stream.reset[];
    t0:2026.09.17D12:00:00;
    .qpipe.job.posbook.on_batch[`market_data;.qt.qetl.job.stream.pb_book_at[t0;`EURUSD;1.10]];
    .qpipe.job.posbook.on_batch[`market_data;.qt.qetl.job.stream.pb_book_at[t0+0D00:00:10;`EURUSD;1.20]];
    .qpipe.job.posbook.on_batch[`executions;.qt.qetl.job.stream.pb_fill_at[t0+0D00:00:10;`EURUSD;1.15]];
    .qunit.assertEquals[.qt.qetl.job.stream.last_rows[]`mark_price;enlist 1.20;"a book stamped at the fill's instant counts (aj's rule)"]};

.qt.qetl.job.stream.test_posbook_a_fill_before_any_book_is_marked_at_its_own_price:{[t]
    .qt.qetl.job.stream.reset[];
    t0:2026.09.17D12:00:00;
    .qpipe.job.posbook.on_batch[`market_data;.qt.qetl.job.stream.pb_book_at[t0+0D00:00:10;`EURUSD;1.20]];
    .qpipe.job.posbook.on_batch[`executions;.qt.qetl.job.stream.pb_fill_at[t0+0D00:00:05;`EURUSD;1.15]];
    .qunit.assertEquals[.qt.qetl.job.stream.last_rows[]`mark_price;enlist 1.15;"no mid at or before the fill: the fill-price fallback, not the later book"];
    .qunit.assertEquals[.qt.qetl.job.stream.last_rows[]`unrealized_pnl;enlist 0f;"so nothing unrealized"]};

.qt.qetl.job.stream.test_posbook_a_late_older_book_does_not_change_later_marks:{[t]
    / #1088: the 12:00:00 book arrives after the 12:00:10 one. A fill at
    / 12:00:20 still sees 1.20; a fill at 12:00:05 sees the older book.
    .qt.qetl.job.stream.reset[];
    t0:2026.09.17D12:00:00;
    .qpipe.job.posbook.on_batch[`market_data;.qt.qetl.job.stream.pb_book_at[t0+0D00:00:10;`EURUSD;1.20]];
    .qpipe.job.posbook.on_batch[`market_data;.qt.qetl.job.stream.pb_book_at[t0;`EURUSD;1.00]];
    .qpipe.job.posbook.on_batch[`executions;.qt.qetl.job.stream.pb_fill_at[t0+0D00:00:20;`EURUSD;1.15],.qt.qetl.job.stream.pb_fill_at[t0+0D00:00:05;`EURUSD;1.15]];
    .qunit.assertEquals[.qt.qetl.job.stream.last_rows[]`mark_price;1.20 1.00;"the newer book is not rewound; the older one marks only the fills before the newer"]};

.qt.qetl.job.stream.test_posbook_marks_each_fill_of_an_out_of_order_batch_at_its_own_time:{[t]
    .qt.qetl.job.stream.reset[];
    t0:2026.09.17D12:00:00;
    .qpipe.job.posbook.on_batch[`market_data;.qt.qetl.job.stream.pb_book_at[t0;`EURUSD;1.10]];
    .qpipe.job.posbook.on_batch[`market_data;.qt.qetl.job.stream.pb_book_at[t0+0D00:00:10;`EURUSD;1.20]];
    .qpipe.job.posbook.on_batch[`executions;.qt.qetl.job.stream.pb_fill_at[t0+0D00:00:12;`EURUSD;1.15],.qt.qetl.job.stream.pb_fill_at[t0+0D00:00:03;`EURUSD;1.15],.qt.qetl.job.stream.pb_fill_at[t0+0D00:00:10;`EURUSD;1.15]];
    .qunit.assertEquals[.qt.qetl.job.stream.last_rows[]`mark_price;1.20 1.10 1.20;"marks follow each fill's time, rows follow arrival order"]};

.qt.qetl.job.stream.test_posbook_marks_a_crypto_fill_to_the_best_venue_mid_as_of_its_time:{[t]
    / a at 10:00:00 (100/102), b at 10:00:02 (101/103), a again at 10:00:08
    / (200/202). A fill at 10:00:03 sees a and b -> 101.5; a fill at 10:00:09
    / sees a (200/202) and b, but b is 7s old: stale, so a alone -> 201; a
    / fill at 10:00:01 sees only a.
    .qt.qetl.job.stream.reset[];
    s:`$"BTC-USDT";
    tob:{[s;v;ts;b;a] .qetl.job.stream.normalizer.normalize[`market_data;`crypto_book;
        update venue:v, source_time:ts from .qt.qetl.job.stream.crypto_book_row[s;b-0 1 2f;a+0 1 2f]]}[s];
    t0:2026.09.17D10:00:00;
    .qt.qetl.job.stream.to_posbook[`market_data;tob[`a;t0;100f;102f],tob[`b;t0+0D00:00:02;101f;103f],tob[`a;t0+0D00:00:08;200f;202f]];
    f:{[s;ts] update time:ts, source_time:ts from .qt.qetl.job.stream.an_execution[ts;s;1;95f;1f]}[s];
    .qpipe.job.posbook.on_batch[`executions;f[t0+0D00:00:03],f[t0+0D00:00:09],f[t0+0D00:00:01]];
    .qunit.assertEquals[.qt.qetl.job.stream.last_rows[]`mark_price;101.5 201 101f;"as of each fill: both venues; the stale one dropped; one venue"]};

.qt.qetl.job.stream.test_posbook_marks_identically_live_and_when_the_log_is_replayed:{[t]
    / The same log, delivered twice from a reset job (a restart's replay
    / rebuilds state from the log, as the first delivery did), marks every
    / fill the same. The full restart-at-every-point check is
    / test_replay_equivalence.q.
    entries:(
        (`market_data;.qt.qetl.job.stream.pb_book_at[2026.09.17D12:00:00;`EURUSD;1.10]);
        (`market_data;.qt.qetl.job.stream.pb_book_at[2026.09.17D12:00:10;`EURUSD;1.20]);
        (`executions;.qt.qetl.job.stream.pb_fill_at[2026.09.17D12:00:05;`EURUSD;1.15]);
        (`market_data;.qt.qetl.job.stream.pb_book_at[2026.09.17D12:00:02;`EURUSD;1.05]);
        (`executions;.qt.qetl.job.stream.pb_fill_at[2026.09.17D12:00:12;`EURUSD;1.15]));
    run:{[entries] .qt.qetl.job.stream.reset[]; {.qpipe.job.posbook.on_batch . x} each entries; raze first each exec rows from .qt.qetl.job.stream.published};
    live:run entries;
    replayed:run entries;
    .qunit.assertEquals[live`mark_price;1.10 1.20;"as of each fill"];
    .qunit.assertEquals[replayed;live;"replay reproduces live"]};

/ --- vectorize ------------------------------------------------------------

.qt.qetl.job.stream.wide_row:{[]
    flip (`time`sym,.qpipe.job.vectorize.wide_level_names)!
        (enlist .qt.qetl.job.stream.d 0;enlist `EURUSD),
        enlist each (1.1-(0.0001*til 11)),(1.1002+(0.0001*til 11))}

.qt.qetl.job.stream.test_vectorize_folds_and_republishes_each_batch:{[t]
    .qt.qetl.job.stream.reset[];
    .qpipe.job.vectorize.on_batch[`wide_orderbook;.qt.qetl.job.stream.wide_row[]];
    out:.qt.qetl.job.stream.last_rows[];
    .qunit.assertEquals[(first exec tbl from .qt.qetl.job.stream.published;count out[0;`bid_prices]);
        (`mkt_orderbook;11);
        "the wide row is folded into eleven-level vectors and published"]};

/ mkt_orderbook carries price ladders and no sizes, as vectorize's header now says: it
/ is not a book cross_book_at reads, and cross_book_at refuses it by name (#3199).
.qt.qetl.job.stream.test_vectorize_publishes_prices_without_sizes_that_cross_book_at_refuses:{[t]
    .qt.qetl.job.stream.reset[];
    .qpipe.job.vectorize.on_batch[`wide_orderbook;.qt.qetl.job.stream.wide_row[]];
    out:.qt.qetl.job.stream.last_rows[];
    .qunit.assertFalse[any `bid_sizes`ask_sizes in cols out;"no size columns"];
    .qunit.assertThrows[.qf.mkt.cross_book_at[;`EURUSD;.qt.qetl.job.stream.d 1;enlist 1e6;`bid`ask`mid];update time:.qt.qetl.job.stream.d 0 from out;
        "cross_book_at: quotes is missing required column(s) bid_sizes, ask_sizes*";"a sweep needs sizes"]};

.qt.qetl.job.stream.test_vectorize_keeps_no_state:{[t]
    / Two identical batches produce two identical publications: nothing
    / accumulates, which is why this job has no buffer to evict.
    .qt.qetl.job.stream.reset[];
    .qpipe.job.vectorize.on_batch[`wide_orderbook;.qt.qetl.job.stream.wide_row[]];
    .qpipe.job.vectorize.on_batch[`wide_orderbook;.qt.qetl.job.stream.wide_row[]];
    .qunit.assertEquals[count .qt.qetl.job.stream.published;2;"each batch stands alone"]};

.qt.qetl.job.stream.test_vectorize_ignores_another_table:{[t]
    .qt.qetl.job.stream.reset[];
    .qpipe.job.vectorize.on_batch[`fx_orderbook;.qt.qetl.job.stream.wide_row[]];
    .qunit.assertEquals[count .qt.qetl.job.stream.published;0;"a batch from another table is ignored"]};

/ --- the adapter's publish, over what the feeds actually send ------------

/ A handle that records the .u.upd message instead of sending it - the
/ integer-handle seam .qtorq.publish applies as h[(`.u.upd;tbl;data)].
.qt.qetl.job.stream.sent:();
.qt.qetl.job.stream.fake_handle:{[m] `.qt.qetl.job.stream.sent set .qt.qetl.job.stream.sent,enlist m; 1};

.qt.qetl.job.stream.test_the_adapter_recognises_the_list_of_columns_form:{[t]
    / Every feed's row builder returns this shape, and so does cryptorust's
    / recorder. Refusing it was invisible while the running stack predated
    / the runner, because the old per-feed scripts sent to .u.upd directly.
    .qunit.assertTrue[.qtorq.is_columns .qpipe.job.fx_trades_feed.fill_rows[0;1;1e6;0;"fx1"];
        "a fill's rows are the list-of-columns form"];
    .qunit.assertTrue[.qtorq.is_columns .qpipe.job.fx_orderbook_feed.tick_rows .qf.demo.spot;
        "and so is a depth tick, whose ladder columns are lists of vectors"];
    .qunit.assertTrue[.qtorq.is_columns .qpipe.job.crypto_mock.fill_rows[`binance_spot;`$"BTC-USDT";1;62000f;0.25;"x"];
        "and a mock crypto fill"]};

.qt.qetl.job.stream.test_the_adapter_still_refuses_a_list_of_atoms:{[t]
    / Invariant 3's own trap: one row of atoms reads as one column each.
    .qunit.assertFalse[.qtorq.is_columns (`EURUSD;1;1.085);"a general list of atoms is not the columns form"];
    .qunit.assertFalse[.qtorq.is_columns ([] a:1 2);"and a table is a table, handled by as_table"];
    .qunit.assertFalse[.qtorq.is_columns ();"an empty list is nothing to publish"]};

.qt.qetl.job.stream.test_the_adapter_sends_columns_straight_through:{[t]
    `.qt.qetl.job.stream.sent set ();
    rows:.qpipe.job.fx_trades_feed.fill_rows[0;1;1e6;0;"fx1"];
    n:.qtorq.publish[.qt.qetl.job.stream.fake_handle;`trades;rows];
    .qunit.assertEquals[n;1;"one row, counted from the first column"];
    .qunit.assertEquals[.qt.qetl.job.stream.sent 0;(.qtorq.accept_fn;`trades;rows);
        "the message is .u.upd's own arguments, untouched"]};

.qt.qetl.job.stream.test_the_adapter_reshapes_a_table_and_a_dict_to_u_upds_shape:{[t]
    / The invariants as_table exists for: a keyed table is unkeyed (2), a
    / dict of atoms is one row of one-element vectors (3), and a `time`
    / column is stripped because the plant stamps its own (1).
    `.qt.qetl.job.stream.sent set ();
    .qtorq.publish[.qt.qetl.job.stream.fake_handle;`trades;([sym:enlist `EURUSD] time:enlist .qt.qetl.job.stream.d 0; side:enlist 1)];
    .qunit.assertEquals[.qt.qetl.job.stream.sent[0;2];(enlist `EURUSD;enlist 1);
        "a keyed table goes out unkeyed and without its time, as column vectors"];
    `.qt.qetl.job.stream.sent set ();
    .qtorq.publish[.qt.qetl.job.stream.fake_handle;`trades;`sym`side!(`EURUSD;1)];
    .qunit.assertEquals[.qt.qetl.job.stream.sent[0;2];(enlist `EURUSD;enlist 1);
        "a dict of atoms is one row, every column a one-element vector"];
    .qunit.assertThrows[.qtorq.publish[.qt.qetl.job.stream.fake_handle;`trades;];(`EURUSD;1);
        "*expected a table*";"a bare list of atoms is refused by name"]};

/ #3189: a string id (fill_id, #3010) in a one-row dict is that row's value, not one row per character.
.qt.qetl.job.stream.test_a_dict_with_a_string_id_is_one_row:{[t]
    `.qt.qetl.job.stream.sent set ();
    n:.qtorq.publish[.qt.qetl.job.stream.fake_handle;`executions;`sym`fill_id`size!(`EURUSD;"F-123";1e6)];
    .qunit.assertEquals[n;1;"one row, not five"];
    .qunit.assertEquals[.qt.qetl.job.stream.sent[0;2];(enlist `EURUSD;enlist "F-123";enlist 1e6);
        "the string is one cell of a one-element column"]};

/ #3341 (ETLSRC3-2): the contract and .qtorq.publish read a one-row dict by different rules - the contract
/ flipped a string-id row into one row per character and withheld it, and publish split a ladder row into one
/ row per level. Both now read a batch through .qetl.job.stream.as_rows.
.qt.qetl.job.stream.test_a_one_row_dict_with_a_string_id_or_a_ladder_is_one_row_to_the_contract_and_to_publish:{[t]
    ex:(cols .qetl.plant.published `executions)!(.qt.qetl.job.stream.d 0;`EURUSD;`fx;1;1e6;1.1;0n;`;"FX123";`;`;`venue);
    .qunit.assertEquals[.qetl.job.stream.contract_problems[`executions;ex];();"the contract takes the string-id row as one row"];
    md:(cols .qetl.plant.published `market_data)!(`EURUSD;`LP_A;`fx;.qt.qetl.job.stream.d 0;1.1 1.09;1e6 2e6;1.2 1.21;1e6 2e6;`venue;1.1;1.2;0N;0N);
    .qunit.assertEquals[.qetl.job.stream.contract_problems[`market_data;md];();"and the ladder row as one row"];
    `.qt.qetl.job.stream.sent set ();
    .qunit.assertEquals[.qtorq.publish[.qt.qetl.job.stream.fake_handle;`market_data;md];1;"publish sends the ladder row as one row"];
    .qunit.assertEquals[.qt.qetl.job.stream.sent[0;2;4];enlist 1.1 1.09;"its ladder one cell"];
    .qunit.assertEquals[count .qetl.job.stream.as_rows[`sym`px;`sym`px!(`X`Y;1 2f)];2;"a dict of vectors is still N rows"];
    cases:(ex;md;`sym`px!(`X`Y;1 2f);`a`b!("xy";"zw");([k:`a`b] v:1 2);([] a:1 2));
    .qunit.assertEquals[.qtorq.as_table each cases;{.qetl.job.stream.as_rows[$[98h=type x; cols x; key x];x]} each cases;"publish's copy of the rule gives the contract's answer"]};

.qt.qetl.job.stream.test_the_adapter_publishes_nothing_for_empty_columns:{[t]
    `.qt.qetl.job.stream.sent set ();
    .qunit.assertEquals[.qtorq.publish[.qt.qetl.job.stream.fake_handle;`trades;(`symbol$();`long$())];0;
        "empty columns are zero rows"];
    .qunit.assertEmpty[.qt.qetl.job.stream.sent;"and nothing is sent"]};

/ --- crypto mock ----------------------------------------------------------

/ The exact column order and types cryptorust's kdb_fills_recorder.rs sends
/ in build_real_upd_message: timestamp (the venue's fill time, source_time),
/ symbol, symbol, long, float, float, float, symbol, string (fill_id, #3010). The mock's whole reason to exist is to be this, row for
/ row, so this is the assertion that matters most in the section.
.qt.qetl.job.stream.recorder_types:12 11 11 7 9 9 9 11 0h

.qt.qetl.job.stream.test_the_mock_publishes_a_book_and_then_fills:{[t]
    .qt.qetl.job.stream.reset[];
    .qpipe.job.crypto_mock.on_timer[];
    .qunit.assertEquals[first exec tbl from .qt.qetl.job.stream.published;`crypto_book;
        "the book goes out first, so no fill prints at a price the tape has not shown"]};

.qt.qetl.job.stream.test_the_mock_converts_fill_hazards_over_its_declared_period:{[t]
    / tick_seconds is the horizon the per-second hazards are scaled to; if it
    / drifts from the declared period the simulated fill rate changes silently.
    declared:.qetl.job.stream.def[`crypto_mock]`period;
    .qunit.assertEquals[.qpipe.job.crypto_mock.tick_seconds;(`float$declared)%1e9;
        "tick_seconds is the declared period in seconds"]};

.qt.qetl.job.stream.test_a_mock_fill_is_the_recorders_wire_shape:{[t]
    / One message per fill, every column a one-element typed vector, no
    / time. Not a table: the recorder does not send one, and a mock that
    / sent the tidier shape would pass here and fail against the plant.
    .qt.qetl.job.stream.reset[];
    r:.qpipe.job.crypto_mock.fill_rows[`binance_spot;`$"BTC-USDT";1;62000f;0.25;"binance_spot-1"];
    .qunit.assertEquals[type each r;.qt.qetl.job.stream.recorder_types;
        "source_time, sym, venue, side, price, size, fee, fee_ccy, fill_id - the recorder's types in the recorder's order"];
    .qunit.assertEquals[distinct count each r;enlist 1;"every column is a one-element vector, never an atom"];
    .qunit.assertEquals[count r;count 1_cols .qpipe.job.executions.crypto_trades;
        "and there are exactly as many as crypto_trades has columns after time"]};

.qt.qetl.job.stream.test_a_mock_fills_fee_is_the_venues_maker_bps_in_the_quote_currency:{[t]
    r:.qpipe.job.crypto_mock.fill_rows[`bybit_spot;`$"ETH-USDT";-1;2000f;2f;"bybit_spot-7"];
    .qt.support.assertApprox[first r 6;2000*2*8%10000;1e-9;"2 ETH at 2000 on bybit's 8bps is 3.2"];
    .qunit.assertEquals[first r 7;`USDT;"charged in the quote currency, which is what comes after the hyphen"]};

.qt.qetl.job.stream.test_the_fill_model_skews_with_toxicity_the_way_cryptorust_does:{[t]
    / Positive toxicity is buy-heavy flow: it lifts the ASK more. Negative
    / hits the bid. The mock keeps the sign convention of QuoteFillSimulator.
    up:.qpipe.job.crypto_mock.skewed[0.4;1f];
    down:.qpipe.job.crypto_mock.skewed[0.4;-1f];
    .qunit.assertTrue[(up 1)>up 0;"buy-heavy flow makes the ask likelier to fill than the bid"];
    .qunit.assertTrue[(down 0)>down 1;"sell-heavy flow, the bid"];
    .qunit.assertEquals[.qpipe.job.crypto_mock.skewed[0.4;0f];0.4 0.4;"and no toxicity leaves them equal"]};

.qt.qetl.job.stream.test_a_fill_takes_a_capped_fraction_of_the_quote:{[t]
    row:first .qpipe.job.crypto_mock.market;
    q:.qpipe.job.crypto_mock.quote_size .qpipe.job.crypto_mock.syms?row`sym;
    / draws: at the touch, both uniforms at 0 (certain fill), fractions 1
    decided:.qpipe.job.crypto_mock.decide[row;1;(1b;0f;0f;1f;1f)];
    .qunit.assertEquals[count decided;2;"both sides filled"];
    .qt.support.assertApprox[decided[0;2];q*.qpipe.job.crypto_mock.max_fill_fraction;1e-12;
        "a fraction of 1 is capped at max_fill_fraction, as the simulator caps it"];
    .qunit.assertEquals[decided[;0];1 -1;"the bid fill is a buy and the ask fill a sell"]};

.qt.qetl.job.stream.test_a_maker_not_at_the_touch_fills_nothing:{[t]
    row:first .qpipe.job.crypto_mock.market;
    .qunit.assertEmpty[.qpipe.job.crypto_mock.decide[row;1;(0b;0f;0f;1f;1f)];
        "outquoted, the maker fills nothing however the dice fall"]};

.qt.qetl.job.stream.test_the_beta_draw_is_in_range:{[t]
    draws:{[i] .qpipe.job.crypto_mock.beta_draw[.qpipe.job.crypto_mock.fill_alpha;.qpipe.job.crypto_mock.fill_beta]} each til 200;
    .qunit.assertTrue[all draws within 0 1f;"a Beta draw is a fraction"];
    / Beta(2,2) has mean a half; 200 draws sit within a few percent of it.
    .qunit.assertTrue[0.15>abs 0.5-avg draws;"and Beta(2,2) draws average about a half"]};

.qt.qetl.job.stream.test_fill_ids_are_unique_per_venue:{[t]
    .qt.qetl.job.stream.reset[];
    keep:.qpipe.job.crypto_mock.run_id;
    .qpipe.job.crypto_mock.run_id:111;
    ids:.qpipe.job.crypto_mock.next_id each 3#`binance_spot;
    / #2566: a restarted mock counts from zero again, under a new run.
    .qetl.job.stream.reset `crypto_mock;
    .qpipe.job.crypto_mock.run_id:222;
    again:.qpipe.job.crypto_mock.next_id `binance_spot;
    .qpipe.job.crypto_mock.run_id:keep;
    .qunit.assertEquals[ids;("binance_spot-111-1";"binance_spot-111-2";"binance_spot-111-3");
        "monotonic within a venue, the way an exchange's own ids are"];
    .qunit.assertEquals[again;"binance_spot-222-1";"and a restart cannot reissue the last run's ids"]};

.qt.qetl.job.stream.test_fx_fill_ids_are_unique_and_survive_a_restart:{[t]
    / #1080: two fills of one pair at one instant must differ by id. The run
    / stamp keeps a restarted feed (counter back at 0) off the ids the HDB holds.
    keep:(.qpipe.job.fx_trades_feed.run_id;.qpipe.job.fx_trades_feed.last_id);
    .qpipe.job.fx_trades_feed.run_id:111; .qpipe.job.fx_trades_feed.last_id:0;
    first_run:.qpipe.job.fx_trades_feed.next_id each til 3;
    .qpipe.job.fx_trades_feed.run_id:222; .qpipe.job.fx_trades_feed.last_id:0;
    second_run:.qpipe.job.fx_trades_feed.next_id[];
    .qpipe.job.fx_trades_feed.run_id:keep 0; .qpipe.job.fx_trades_feed.last_id:keep 1;
    .qunit.assertEquals[first_run;("fx-111-1";"fx-111-2";"fx-111-3");"counted within a run"];
    .qunit.assertEquals[second_run;"fx-222-1";"and a new run cannot reissue the old run's ids"]};

.qt.qetl.job.stream.test_the_fx_fill_row_carries_its_id_last_as_trades_declares:{[t]
    rows:.qpipe.job.fx_trades_feed.fill_rows[0;1;1e6;0;"fx9"];
    .qunit.assertEquals[last rows;enlist "fx9";"the id is the final column"];
    .qunit.assertEquals[last cols .qetl.plant.shape `trades;`fill_id;"matching the table's last column"]};

.qt.qetl.job.stream.test_the_mock_publishes_no_sim_fills:{[t]
    / The paper strategy's table. A mock that published it would tempt a
    / position engine into consuming it.
    .qunit.assertFalse[`crypto_sim_fills in .qetl.job.stream.def[`crypto_mock]`outputs;
        "crypto_sim_fills is not something this mock claims to publish"]};

/ --- the normalizers and posbook over them -------------------------------

.qt.qetl.job.stream.crypto_fill:{[s;side;price;size]
    ([] time:enlist .qt.qetl.job.stream.d 0; source_time:enlist .qt.qetl.job.stream.d 0; sym:enlist s; venue:enlist `binance_spot; side:enlist side;
        price:enlist price; size:enlist size; fee:enlist 0f;
        fee_ccy:enlist `USDT; fill_id:enlist "binance_spot-1")}

.qt.qetl.job.stream.fx_fill:{[s;side;price;size]
    ([] time:enlist .qt.qetl.job.stream.d 0; sym:enlist s; side:enlist side; price:enlist price;
        size:enlist size; pip_factor:enlist 10000; fill_id:enlist "fx1")}

/ source_time deliberately EARLIER than time: the venue stamped it before
/ this stack received it, which is the whole reason crypto_book carries both.
/ A market_data mapping that went back to reading `time` would produce a
/ book dated d 0 instead of d[0]-0D00:00:02, and say so here.
.qt.qetl.job.stream.crypto_book_row:{[s;bid;ask]
    ([] time:enlist .qt.qetl.job.stream.d 0; source_time:enlist (.qt.qetl.job.stream.d[0])-0D00:00:02; venue:enlist `binance_spot; sym:enlist s;
        bid_prices:enlist bid; bid_sizes:enlist 3#0.5; ask_prices:enlist ask; ask_sizes:enlist 3#0.5)}

/ Deliver a normalizer's published rows to posbook the way the plant would:
/ as a table with `time` stamped in front.
.qt.qetl.job.stream.to_posbook:{[t;x] .qpipe.job.posbook.on_batch[t;`time xcols update time:.qt.qetl.job.stream.d[0] from x]; count x}

.qt.qetl.job.stream.test_the_executions_normalizer_spells_both_fill_tables_one_way:{[t]
    .qt.qetl.job.stream.reset[];
    .qpipe.job.executions.on_batch[`trades;.qt.qetl.job.stream.fx_fill[`EURUSD;1;1.085;1e6]];
    .qpipe.job.executions.on_batch[`crypto_trades;.qt.qetl.job.stream.crypto_fill[`$"BTC-USDT";-1;62000f;0.25]];
    out:raze first each exec rows from .qt.qetl.job.stream.published;
    .qunit.assertEquals[distinct exec tbl from .qt.qetl.job.stream.published;enlist `executions;
        "both go out on the one canonical table"];
    .qunit.assertEquals[exec venue from out;`fx`binance_spot;"each attributed to its venue"];
    .qunit.assertEquals[cols out;cols .qpipe.job.executions.executions;"in the canonical columns"]};

.qt.qetl.job.stream.test_a_normalizer_drops_a_table_that_is_not_its_source:{[t]
    .qt.qetl.job.stream.reset[];
    .qpipe.job.executions.on_batch[`quote;([] time:enlist .qt.qetl.job.stream.d 0; sym:enlist `EURUSD; bid:enlist 1f; ask:enlist 1.1)];
    .qunit.assertEmpty[.qt.qetl.job.stream.published;"a batch on a table that is not a source is not normalized"]};

.qt.qetl.job.stream.test_posbook_folds_an_fx_and_a_crypto_fill_into_one_book:{[t]
    / The point of the normalizers: one job, one book, two markets, and
    / posbook itself knows nothing about either.
    .qt.qetl.job.stream.reset[];
    .qt.qetl.job.stream.to_posbook[`executions;.qetl.job.stream.normalizer.normalize[`executions;`trades;.qt.qetl.job.stream.fx_fill[`EURUSD;1;1.085;1e6]]];
    .qt.qetl.job.stream.to_posbook[`executions;.qetl.job.stream.normalizer.normalize[`executions;`crypto_trades;.qt.qetl.job.stream.crypto_fill[`$"BTC-USDT";1;62000f;0.5]]];
    .qunit.assertEquals[count .qpipe.job.posbook.book;2;"one position per instrument, whichever market"];
    .qt.support.assertApprox[(.qpipe.job.posbook.book`$"BTC-USDT")`qty;0.5;1e-12;"long half a bitcoin"];
    .qt.support.assertApprox[(.qpipe.job.posbook.book`EURUSD)`qty;1e6;1e-9;"and a million euros"]};

.qt.qetl.job.stream.test_posbook_marks_to_whichever_book_market_data_saw:{[t]
    .qt.qetl.job.stream.reset[];
    .qt.qetl.job.stream.to_posbook[`market_data;.qetl.job.stream.normalizer.normalize[`market_data;`crypto_book;.qt.qetl.job.stream.crypto_book_row[`$"BTC-USDT";61999 61998 61997f;62001 62002 62003f]]];
    .qt.qetl.job.stream.to_posbook[`market_data;.qetl.job.stream.normalizer.normalize[`market_data;`quote;([] time:enlist .qt.qetl.job.stream.d 0; sym:enlist `EURUSD; bid:enlist 1.0849; ask:enlist 1.0851;
        bsize:enlist 1000000; asize:enlist 1000000; src:enlist `UQFFX)]];
    .qt.qetl.job.stream.to_posbook[`executions;.qetl.job.stream.normalizer.normalize[`executions;`crypto_trades;.qt.qetl.job.stream.crypto_fill[`$"BTC-USDT";1;61000f;1f]]];
    row:.qt.qetl.job.stream.last_rows[];
    .qt.support.assertApprox[first row`mark_price;62000f;1e-9;"the crypto mid, off the ladder's first level"];
    .qt.support.assertApprox[first row`unrealized_pnl;1000f;1e-9;"bought at 61000, marked at 62000"];
    .qt.support.assertApprox[.qt.qetl.job.stream.pb_latest_mid`EURUSD;1.085;1e-9;"and the FX mid is cached alongside it"]};

.qt.qetl.job.stream.test_posbook_no_longer_reads_the_raw_tables:{[t]
    .qunit.assertEquals[.qetl.job.stream.def[`posbook]`subscribe_to;`executions`market_data;
        "posbook subscribes to the two normalizers and nothing else"];
    .qt.qetl.job.stream.reset[];
    .qpipe.job.posbook.on_batch[`trades;.qt.qetl.job.stream.fx_fill[`EURUSD;1;1.085;1e6]];
    .qunit.assertEmpty[.qpipe.job.posbook.book;"a raw trades batch, were one to arrive, moves nothing"]};

.qt.qetl.job.stream.test_the_mock_reaches_posbook_through_both_normalizers:{[t]
    / The mock's rows, delivered the way the plant would deliver them, run
    / through executions and market_data and land in the one book.
    .qt.qetl.job.stream.reset[];
    as_table:{[cols_after_time;r] update time:.qt.qetl.job.stream.d[0] from flip cols_after_time!r};
    / the mock's public trades (#3013) are the market's flow, not our fills: neither normalizer takes them
    .qetl.job.stream.wire[`crypto_mock;{[as_table;tbl;r]
        if[tbl=`crypto_public_trades; :1];
        norm:$[tbl=`crypto_book;`market_data;`executions];
        .qt.qetl.job.stream.to_posbook[norm;.qetl.job.stream.normalizer.normalize[norm;tbl;`time xcols as_table[
            $[tbl=`crypto_book;`source_time`venue`sym`bid_prices`bid_sizes`ask_prices`ask_sizes;
              `source_time`sym`venue`side`price`size`fee`fee_ccy`fill_id];r]]];
        1}[as_table]];
    do[20;.qpipe.job.crypto_mock.on_timer[]];
    .qunit.assertTrue[0<count .qpipe.job.posbook.book;
        "twenty ticks at a 30% touch share is enough for at least one fill to reach the book"];
    .qunit.assertTrue[all (exec sym from .qpipe.job.posbook.book) in .qpipe.job.crypto_mock.syms;
        "and every position is in a symbol the mock trades"];
    .qunit.assertTrue[all (exec sym from .qpipe.job.posbook.book) in exec sym from .qpipe.job.posbook.crypto_tob`rows;
        "each marked against the mock's own books, through market_data"]};

.qt.qetl.job.stream.test_posbook_marks_a_crypto_fill_to_the_best_mid_across_venues:{[t]
    / The library's one reference price (#886): the highest bid and lowest
    / ask any fresh venue shows, not whichever venue published last.
    .qt.qetl.job.stream.reset[];
    book:{[v;bid;ask] .qetl.job.stream.normalizer.normalize[`market_data;`crypto_book;
        update venue:v from .qt.qetl.job.stream.crypto_book_row[`$"BTC-USDT";bid;ask]]};
    .qt.qetl.job.stream.to_posbook[`market_data;book[`binance_spot;62000 61999 61998f;62010 62011 62012f]];
    .qt.qetl.job.stream.to_posbook[`market_data;book[`kraken;62004 62003 62002f;62008 62009 62010f]];
    .qt.qetl.job.stream.to_posbook[`executions;.qetl.job.stream.normalizer.normalize[`executions;`crypto_trades;.qt.qetl.job.stream.crypto_fill[`$"BTC-USDT";1;61000f;1f]]];
    .qt.support.assertApprox[first .qt.qetl.job.stream.last_rows[]`mark_price;62006f;1e-9;
        "best bid 62004 from kraken, best ask 62008 from kraken: 62006, not binance's 62005"]};

.qt.qetl.job.stream.test_posbook_does_not_mark_a_crypto_fill_to_a_stale_venue:{[t]
    / Age is judged on source_time (#1049): the book and the fill reach the
    / plant together, but the venue quoted twelve seconds before the fill.
    .qt.qetl.job.stream.reset[];
    .qt.qetl.job.stream.to_posbook[`market_data;.qetl.job.stream.normalizer.normalize[`market_data;`crypto_book;
        .qt.qetl.job.stream.crypto_book_row[`$"BTC-USDT";62000 61999 61998f;62010 62011 62012f]]];
    .qt.qetl.job.stream.to_posbook[`executions;.qetl.job.stream.normalizer.normalize[`executions;`crypto_trades;
        update time:.qt.qetl.job.stream.d[10], source_time:.qt.qetl.job.stream.d[10] from .qt.qetl.job.stream.crypto_fill[`$"BTC-USDT";1;61000f;1f]]];
    .qt.support.assertApprox[first .qt.qetl.job.stream.last_rows[]`mark_price;61000f;1e-9;
        "no fresh venue: marked at the fill's own price, as an unquoted sym is"]};

/ An unmarked fill is warned about for its own reason (#3199): a fill after a
/ quiet venue's book is unmarked for staleness, not because it is older than the
/ retained history - before, every one was blamed on retention.
.qt.qetl.job.stream.test_posbook_names_why_a_held_syms_fill_is_unmarked:{[t]
    .qt.qetl.job.stream.reset[];
    .qt.qetl.job.stream.to_posbook[`market_data;.qetl.job.stream.normalizer.normalize[`market_data;`crypto_book;
        .qt.qetl.job.stream.crypto_book_row[`$"BTC-USDT";62000 61999 61998f;62010 62011 62012f]]];
    stale:.qetl.job.stream.normalizer.normalize[`executions;`crypto_trades;
        update time:.qt.qetl.job.stream.d[10], source_time:.qt.qetl.job.stream.d[10] from .qt.qetl.job.stream.crypto_fill[`$"BTC-USDT";1;61000f;1f]];
    early:update source_time:.qt.qetl.job.stream.d[-10], fill_id:enlist "early" from stale;
    lines:.qt.support.captured_log[0b] {[x;unused] .qt.qetl.job.stream.to_posbook[`executions;x]}[stale,early];
    warned:{x where x like "fills*marked at their own price"} lines[;2];
    .qunit.assertEquals[asc warned;asc ("fills with no book fresh at their time were marked at their own price";"fills older than the retained mid history were marked at their own price");"one fill of each reason, each named"];
    counts:(lines where lines[;2] like "fills*marked at their own price")[;3]@\:`fills;
    .qunit.assertEquals[counts;1 1;"each counts its one fill, as a long"]};

.qt.qetl.job.stream.test_posbook_ages_a_crypto_book_on_source_time_not_arrival:{[t]
    / #1049: a book the plant received ten seconds late was still quoted two
    / seconds before the fill, so it is fresh at the fill.
    .qt.qetl.job.stream.reset[];
    m:.qetl.job.stream.normalizer.normalize[`market_data;`crypto_book;
        .qt.qetl.job.stream.crypto_book_row[`$"BTC-USDT";62000 61999 61998f;62010 62011 62012f]];
    .qpipe.job.posbook.on_batch[`market_data;`time xcols update time:.qt.qetl.job.stream.d[10] from m];
    .qt.qetl.job.stream.to_posbook[`executions;.qetl.job.stream.normalizer.normalize[`executions;`crypto_trades;
        .qt.qetl.job.stream.crypto_fill[`$"BTC-USDT";1;61000f;1f]]];
    .qt.support.assertApprox[first .qt.qetl.job.stream.last_rows[]`mark_price;62005f;1e-9;
        "the venue's own stamp is two seconds before the fill: marked at its mid"]};

.qt.qetl.job.stream.test_posbook_does_not_let_a_late_older_book_rewind_its_venue:{[t]
    / #1049: binance and okx quote 100/101 at source 10:00:01, then a
    / delayed okx 90/91 stamped 10:00:00 arrives. last_value's rule: a book
    / older than the venue's held one is dropped, so okx stays 100/101.
    .qt.qetl.job.stream.reset[];
    s:`$"BTC-USDT";
    book:{[s;v;st;b;a] .qetl.job.stream.normalizer.normalize[`market_data;`crypto_book;
        update venue:v, source_time:st from .qt.qetl.job.stream.crypto_book_row[s;b-0 1 2f;a+0 1 2f]]}[s];
    .qt.qetl.job.stream.to_posbook[`market_data;book[`binance;.qt.qetl.job.stream.d[1];100f;101f],book[`okx;.qt.qetl.job.stream.d[1];100f;101f]];
    .qt.qetl.job.stream.to_posbook[`market_data;book[`okx;.qt.qetl.job.stream.d[0];90f;91f]];
    .qunit.assertEquals[exec time from .qpipe.job.posbook.crypto_tob[`rows] where venue=`okx;.qt.qetl.job.stream.d[0 1];
        "okx's older book sits at its own time, behind the newer"];
    .qt.qetl.job.stream.to_posbook[`executions;.qetl.job.stream.normalizer.normalize[`executions;`crypto_trades;
        update time:.qt.qetl.job.stream.d[2], source_time:.qt.qetl.job.stream.d[2] from .qt.qetl.job.stream.crypto_fill[s;1;100f;1f]]];
    .qt.support.assertApprox[first .qt.qetl.job.stream.last_rows[]`mark_price;100.5;1e-9;
        "marked at 100.5, not 95.5 off a crossed 100/91"];
    lv:.qpipe.job.last_value.apply[.qpipe.job.last_value.state;.qpipe.job.last_value.tob;
        update time:.qt.qetl.job.stream.d[3] from book[`binance;.qt.qetl.job.stream.d[1];100f;101f],book[`okx;.qt.qetl.job.stream.d[1];100f;101f],book[`okx;.qt.qetl.job.stream.d[0];90f;91f]];
    .qunit.assertEquals[first exec mid from lv`state;100.5;"the price last_value publishes for the same books"]};

.qt.qetl.job.stream.test_posbook_marks_a_fill_reported_after_the_venues_requote_as_of_its_time:{[t]
    / #1058 reversed (#1229): a fill executed at 10:00:00.000 is reported
    / after binance requotes 100/102 at .100 and okx 101/103 at .200. No top
    / is at or before the execution, so it takes its own price (95); a fill
    / at .250 sees both venues: best bid 101, best ask 102 -> 101.5.
    .qt.qetl.job.stream.reset[];
    s:`$"BTC-USDT";
    book:{[s;v;st;b;a] .qetl.job.stream.normalizer.normalize[`market_data;`crypto_book;
        update venue:v, source_time:st from .qt.qetl.job.stream.crypto_book_row[s;b-0 1 2f;a+0 1 2f]]}[s];
    books:book[`binance;.qt.qetl.job.stream.d[0]+0D00:00:00.100;100f;102f],book[`okx;.qt.qetl.job.stream.d[0]+0D00:00:00.200;101f;103f];
    .qt.qetl.job.stream.to_posbook[`market_data;books];
    f:{[s;ts] update time:ts, source_time:ts from .qt.qetl.job.stream.an_execution[ts;s;1;95f;1f]}[s];
    .qpipe.job.posbook.on_batch[`executions;f[.qt.qetl.job.stream.d[0]],f[.qt.qetl.job.stream.d[0]+0D00:00:00.250]];
    .qunit.assertEquals[.qt.qetl.job.stream.last_rows[]`mark_price;95 101.5;"before every top: its own price; after both: the best mid then"]};

.qt.qetl.job.stream.test_posbook_marks_a_crypto_batch_at_each_fills_own_time:{[t]
    / The venue quoted 100/101 at 10:00:01. A fill stamped 10:00:02 sees it
    / (100.5); one stamped 10:00:00, in the same batch, does not (own price).
    .qt.qetl.job.stream.reset[];
    s:`$"BTC-USDT";
    .qt.qetl.job.stream.to_posbook[`market_data;.qetl.job.stream.normalizer.normalize[`market_data;`crypto_book;
        update source_time:.qt.qetl.job.stream.d[1] from .qt.qetl.job.stream.crypto_book_row[s;100 99 98f;101 102 103f]]];
    f:{[s;ts;px] update time:ts, source_time:ts from .qt.qetl.job.stream.an_execution[ts;s;1;px;1f]}[s];
    .qpipe.job.posbook.on_batch[`executions;f[.qt.qetl.job.stream.d[2];90f],f[.qt.qetl.job.stream.d[0];91f]];
    .qunit.assertEquals[.qt.qetl.job.stream.last_rows[]`mark_price;100.5 91;"each fill at its own time, whatever the order"]};

/ --- fx orders feed -------------------------------------------------------

.qt.qetl.job.stream.test_the_orders_feed_publishes_one_order_a_tick:{[t]
    .qt.qetl.job.stream.reset[];
    .qpipe.job.fx_orders_feed.on_timer[];
    .qunit.assertEquals[(count .qt.qetl.job.stream.published;first exec tbl from .qt.qetl.job.stream.published);(1;`orders);
        "a tick publishes exactly one order, onto orders"]};

.qt.qetl.job.stream.test_an_orders_row_is_one_element_vectors:{[t]
    / The plant takes its row count from column length, so an atom column
    / makes a one-row batch read as a one-COLUMN batch.
    .qt.qetl.job.stream.reset[];
    .qpipe.job.fx_orders_feed.on_timer[];
    .qunit.assertEquals[distinct count each .qt.qetl.job.stream.last_rows[];enlist 1;
        "every column is a one-element vector, never a bare atom"]};

.qt.qetl.job.stream.test_the_orders_feed_emits_statuses_that_are_not_fills:{[t]
    / The positions service exists partly to filter these out, and a feed
    / that only ever emitted fills would let it be written without a
    / filter and still pass.
    .qunit.assertTrue[any not .qpipe.job.fx_orders_feed.statuses=.qpipe.job.executions.filled_status;
        "order flow carries cancels and rejects, not only fills"]};

/ The header's claims about the flow (#3199): one row per order, in the status it ended
/ in - never a separate new-order row - and half of the drawn statuses filled.
.qt.qetl.job.stream.test_the_orders_feed_mix_is_half_filled_one_final_status_per_order:{[t]
    .qunit.assertEquals[avg .qpipe.job.fx_orders_feed.statuses=.qpipe.job.executions.filled_status;0.5;"two of four statuses filled"];
    .qunit.assertFalse[`new in .qpipe.job.fx_orders_feed.statuses;"no new-order status: the row is the order's end"]};

/ #2888: as the trades feed - the orders feed is the only source of desk
/ fills with a book, so one that only bought would make fx_positions' demo
/ book only grow.
.qt.qetl.job.stream.test_the_orders_feed_produces_both_sides:{[t]
    .qt.qetl.job.stream.reset[];
    do[64;.qpipe.job.fx_orders_feed.on_timer[]];
    sides:raze {first[x] 4} each exec rows from .qt.qetl.job.stream.published;
    .qunit.assertEquals[asc distinct sides;-1 1;"buys and sells, and no other side"]};

.qt.qetl.job.stream.test_an_order_id_is_unique_within_a_run:{[t]
    .qt.qetl.job.stream.reset[];
    .qpipe.job.fx_orders_feed.on_timer[];
    .qpipe.job.fx_orders_feed.on_timer[];
    / The feed publishes a list of column vectors, so each recorded batch
    / is that list and its order ids are the first of them.
    ids:raze first each first each exec rows from .qt.qetl.job.stream.published;
    .qunit.assertEquals[count distinct ids;2;"two orders, two ids"]};

.qt.qetl.job.stream.test_an_order_id_does_not_restart_at_one:{[t]
    / #1265: the counter was 0 in every process, so a feed restarted the same
    / day reissued 1,2,3... and executions' fill_id (`$string order_id)
    / repeated. A process's first id must sit at its start stamp, clear of
    / any counter-from-zero run that came before it.
    first_id:.qpipe.job.fx_orders_feed.last_id+1;
    .qunit.assertTrue[first_id>"j"$1e6*86400;
        "the first order id is seeded from the process start, not from 0"];
    / #1324: nanoseconds since 2000 put ids above 2^53, which a JSON consumer
    / cannot hold exactly.
    .qunit.assertTrue[first_id<"j"$2 xexp 53;"an id a JSON consumer can hold exactly"];
    / A restart: orders issued by this run, then a fresh seed taken later.
    / The new run must begin above everything the old one published.
    .qt.qetl.job.stream.reset[];
    .qpipe.job.fx_orders_feed.on_timer[];
    .qpipe.job.fx_orders_feed.on_timer[];
    .qpipe.job.fx_orders_feed.on_timer[];
    .qunit.assertTrue[.qpipe.job.fx_orders_feed.seed_id[]>.qpipe.job.fx_orders_feed.last_id;
        "a restarted feed's seed is above every id the previous run issued"]};

/ --- fx positions ---------------------------------------------------------

/ Four orders: a buy and a sell that net on one book, a cancel that must
/ not count, and a fill on a second book that must not merge with the
/ first. Round prices so every expected figure is exact.
.qt.qetl.job.stream.orders_batch:{[]
    ([] time:.qt.qetl.job.stream.d each til 4; order_id:1 2 3 4;
        sym:`EURUSD`EURUSD`EURUSD`EURUSD;
        book:`london`london`london`newyork;
        product:`spot`spot`spot`spot;
        side:1 -1 1 1;
        size:1000000 400000 5000000 250000f;
        price:1.0850 1.0860 1.0855 1.0851;
        order_status:`filled`filled`cancelled`filled)}

/ Deliver orders to fx_positions the way the plant would (#885): through the
/ executions normalizer, as a table with `time` stamped in front.
.qt.qetl.job.stream.to_fx_positions:{[x]
    .qpipe.job.fx_positions.on_batch[`executions;
        `time xcols update time:.qt.qetl.job.stream.d[0] from .qetl.job.stream.normalizer.normalize[`executions;`orders;x]]}

.qt.qetl.job.stream.test_positions_net_only_filled_orders:{[t]
    .qt.qetl.job.stream.reset[];
    .qt.qetl.job.stream.to_fx_positions[.qt.qetl.job.stream.orders_batch[]];
    .qunit.assertEquals[count .qpipe.job.fx_positions.positions;2;
        "two positions - the cancelled 5mm buy is not one of them"];
    .qt.support.assertApprox[.qpipe.job.fx_positions.positions[`EURUSD`london`spot]`base_qty;600000f;1e-9;
        "and it did not move london's, which is 1mm bought less 400k sold"]};

.qt.qetl.job.stream.test_positions_drop_and_log_a_null_priced_fill:{[t]
    .qt.qetl.job.stream.reset[];
    saved:.qetl.log.ch.warn;
    `.qetl.log.ch.warn set {[channel;text;fields] `.qt.qetl.job.stream.fx_warned set (channel;text;fields);};
    b:update price:0n from .qt.qetl.job.stream.orders_batch[] where order_id=2;
    r:@[{.qt.qetl.job.stream.to_fx_positions[x]; 1b};b;{[saved;e] `.qetl.log.ch.warn set saved; 'e}[saved]];
    `.qetl.log.ch.warn set saved;
    .qunit.assertEquals[r;1b;"a null-priced fill does not crash the stream job"];
    .qunit.assertEquals[(.qt.qetl.job.stream.fx_warned 0);`transform;"it is logged on the transform channel"];
    .qunit.assertEquals[(.qt.qetl.job.stream.fx_warned 2)`job;`fx_positions;"naming the job as a field"];
    .qunit.assertEquals[(.qt.qetl.job.stream.fx_warned 2)`fills;1j;"naming how many"];
    .qt.support.assertApprox[.qpipe.job.fx_positions.positions[`EURUSD`london`spot]`base_qty;1000000f;1e-9;
        "and the unpriced 400k sale is in neither leg of london's book"];
    .qt.support.assertApprox[.qpipe.job.fx_positions.positions[`EURUSD`london`spot]`quote_qty;-1085000f;1e-6;
        "the priced buy keeps both"]};

/ #2878: order 7 filled, delivered twice (a redelivery, a later plant row),
/ is one fill - as order_quality and the markouts count it - not two.
/ Normalized through executions, so the fill_id is the order id.
.qt.qetl.job.stream.redelivered_fills:{[]
    o:([] time:.qt.qetl.job.stream.d each til 4; order_id:7 7 9 8;
        sym:4#`EURUSD; book:4#`london; product:4#`spot; side:1 1 1 -1;
        size:1000000 1000000 2000000 500000f; price:1.1 1.1 1.2 1.3; order_status:4#`filled);
    / each order row as the plant delivers it, one batch per row
    {[o] `time xcols update time:o`time from .qetl.job.stream.normalizer.normalize[`executions;`orders;enlist o]} each o}

.qt.qetl.job.stream.test_positions_net_a_redelivered_fill_once:{[t]
    .qt.qetl.job.stream.reset[];
    saved:.qetl.log.ch.warn;
    `.qetl.log.ch.warn set {[channel;text;fields] `.qt.qetl.job.stream.fx_warned set (channel;text;fields);};
    r:@[{.qpipe.job.fx_positions.on_batch[`executions;] each x; 1b};.qt.qetl.job.stream.redelivered_fills[];{[saved;e] `.qetl.log.ch.warn set saved; 'e}[saved]];
    `.qetl.log.ch.warn set saved;
    .qunit.assertEquals[r;1b;"the batches are taken"];
    p:.qpipe.job.fx_positions.positions[`EURUSD`london`spot];
    .qt.support.assertApprox[p`base_qty;2500000f;1e-9;"1mm + 2mm - 500k: the redelivered 1mm is netted once"];
    .qunit.assertEquals[p`fill_count;3j;"three fills, not four"];
    .qunit.assertEquals[(.qt.qetl.job.stream.fx_warned 2)`fills;1j;"the repeat is dropped and counted"]};

.qt.qetl.job.stream.test_posbook_applies_a_redelivered_fill_once:{[t]
    .qt.qetl.job.stream.reset[];
    .qpipe.job.posbook.on_batch[`executions;] each .qt.qetl.job.stream.redelivered_fills[];
    .qunit.assertEquals[exec qty from 0!.qpipe.job.posbook.book;enlist 2500000f;"the redelivered 1mm is applied once"]};

/ #3506: a fill whose first delivery cannot be applied (no price) is dropped BEFORE its identity is recorded, so
/ its corrected redelivery is a first delivery and reaches the book. Recorded first, the good row was dropped as
/ already applied and both books stayed empty.
.qt.qetl.job.stream.corrected_fill:{[px]
    ([] time:enlist .qt.qetl.job.stream.d 0; source_time:enlist .qt.qetl.job.stream.d 0; sym:enlist `EURUSD; venue:enlist `fx; side:enlist 1;
        size:enlist 1000000f; price:enlist px; fee:enlist 0f; fee_ccy:enlist `USD; fill_id:enlist enlist "7"; book:enlist `london; product:enlist `spot; clock:enlist `venue)}

.qt.qetl.job.stream.test_positions_net_the_corrected_redelivery_of_an_unusable_fill:{[t]
    .qt.qetl.job.stream.reset[];
    .qpipe.job.fx_positions.on_batch[`executions;.qt.qetl.job.stream.corrected_fill 0n];
    .qpipe.job.fx_positions.on_batch[`executions;update time:.qt.qetl.job.stream.d 1 from .qt.qetl.job.stream.corrected_fill 1.1];
    .qt.support.assertApprox[.qpipe.job.fx_positions.positions[`EURUSD`london`spot]`base_qty;1000000f;1e-9;"the fill with a price is netted"]};

.qt.qetl.job.stream.test_posbook_applies_the_corrected_redelivery_of_an_unusable_fill:{[t]
    .qt.qetl.job.stream.reset[];
    .qpipe.job.posbook.on_batch[`executions;.qt.qetl.job.stream.corrected_fill 0n];
    .qpipe.job.posbook.on_batch[`executions;update time:.qt.qetl.job.stream.d 1 from .qt.qetl.job.stream.corrected_fill 1.1];
    .qunit.assertEquals[exec qty from 0!.qpipe.job.posbook.book;enlist 1000000f;"the fill with a price is applied"]};

/ The same fill twice in ONE batch is also one fill; a fill with no id has
/ no identity, so two of them are two fills.
.qt.qetl.job.stream.test_positions_net_a_fill_repeated_within_a_batch_once:{[t]
    .qt.qetl.job.stream.reset[];
    b:raze .qt.qetl.job.stream.redelivered_fills[];
    .qpipe.job.fx_positions.on_batch[`executions;update time:.qt.qetl.job.stream.d 0 from b];
    .qt.support.assertApprox[.qpipe.job.fx_positions.positions[`EURUSD`london`spot]`base_qty;2500000f;1e-9;"one batch, the repeat netted once"];
    .qt.qetl.job.stream.reset[];
    .qpipe.job.fx_positions.on_batch[`executions;update fill_id:(count i)#enlist "" from b];
    .qt.support.assertApprox[.qpipe.job.fx_positions.positions[`EURUSD`london`spot]`base_qty;3500000f;1e-9;"no fill_id, no identity: every row is netted"]};

/ #3312: a venue numbers its fills per symbol, so a GBPUSD fill numbered like
/ a EURUSD one is a fill of its own, not a redelivery: the identity is
/ (venue; sym; fill_id). Before, the second symbol's fill was dropped.
.qt.qetl.job.stream.same_id_two_syms:{[]
    ([] time:.qt.qetl.job.stream.d each 0 1; source_time:.qt.qetl.job.stream.d each 0 1; sym:`EURUSD`GBPUSD; venue:2#`fx; side:1 1;
        size:1000000 2000000f; price:1.1 1.3; fee:0 0f; fee_ccy:`USD`USD; fill_id:("123";"123"); book:2#`london; product:2#`spot; clock:`venue`venue)}

.qt.qetl.job.stream.test_positions_keep_a_same_id_fill_of_another_sym:{[t]
    .qt.qetl.job.stream.reset[];
    .qpipe.job.fx_positions.on_batch[`executions;.qt.qetl.job.stream.same_id_two_syms[]];
    .qt.support.assertApprox[.qpipe.job.fx_positions.positions[`GBPUSD`london`spot]`base_qty;2000000f;1e-9;"the GBPUSD fill is netted"];
    .qt.support.assertApprox[.qpipe.job.fx_positions.positions[`EURUSD`london`spot]`base_qty;1000000f;1e-9;"beside the EURUSD one"]};

.qt.qetl.job.stream.test_posbook_keeps_a_same_id_fill_of_another_sym:{[t]
    .qt.qetl.job.stream.reset[];
    .qpipe.job.posbook.on_batch[`executions;.qt.qetl.job.stream.same_id_two_syms[]];
    .qunit.assertEquals[exec sym!qty from 0!.qpipe.job.posbook.book;`EURUSD`GBPUSD!1000000 2000000f;"both symbols' fills are applied"];
    .qt.qetl.job.stream.reset[];
    .qpipe.job.posbook.on_batch[`executions;] each enlist each .qt.qetl.job.stream.same_id_two_syms[];
    .qunit.assertEquals[exec sym!qty from 0!.qpipe.job.posbook.book;`EURUSD`GBPUSD!1000000 2000000f;"in separate batches too"]};

/ #2533: apply_desk_fills now refuses a negative size, so net_fills drops
/ it as it drops a null rather than losing the whole batch.
.qt.qetl.job.stream.test_positions_drop_a_negative_size_fill:{[t]
    saved:.qetl.log.ch.warn;
    `.qetl.log.ch.warn set {[channel;text;fields] `.qt.qetl.job.stream.fx_warned set (channel;text;fields);};
    b:([] sym:2#`EURUSD; book:2#`london; product:2#`spot; side:1 1; size:1000000 -400000f; price:1.085 1.086);
    r:@[.qpipe.job.fx_positions.net_fills[.qpipe.job.fx_positions.desk_book];b;{[saved;e] `.qetl.log.ch.warn set saved; 'e}[saved]];
    `.qetl.log.ch.warn set saved;
    .qunit.assertEquals[(.qt.qetl.job.stream.fx_warned 2)`fills;1j;"the negative-size fill is dropped and counted"];
    .qt.support.assertApprox[first r`base_qty;1000000f;1e-9;"and the good buy is still netted"]};

.qt.qetl.job.stream.test_positions_keep_the_books_apart:{[t]
    .qt.qetl.job.stream.reset[];
    .qt.qetl.job.stream.to_fx_positions[.qt.qetl.job.stream.orders_batch[]];
    .qt.support.assertApprox[.qpipe.job.fx_positions.positions[`EURUSD`newyork`spot]`base_qty;250000f;1e-9;
        "newyork's fill is its own position, not netted into london's"]};

.qt.qetl.job.stream.test_positions_ignore_a_table_they_did_not_subscribe_to:{[t]
    .qt.qetl.job.stream.reset[];
    .qpipe.job.fx_positions.on_batch[`trades;([] time:enlist .qt.qetl.job.stream.d 0; sym:enlist `EURUSD;
        side:enlist 1; price:enlist 1.085; size:enlist 1e6; pip_factor:enlist 10000; fill_id:enlist "f1")];
    .qunit.assertEmpty[.qpipe.job.fx_positions.positions;"a batch on another table moves nothing"]};

.qt.qetl.job.stream.test_desk_exposure_and_pnl_net_the_same_fills:{[t]
    / #885: both views read executions, so a desk fill, an FX trades fill and
    / a crypto fill reach both, and their totals per sym agree.
    .qt.qetl.job.stream.reset[];
    execs:raze {[tbl;rows] `time xcols update time:.qt.qetl.job.stream.d[0] from .qetl.job.stream.normalizer.normalize[`executions;tbl;rows]}'[
        `orders`trades`crypto_trades;
        (.qt.qetl.job.stream.orders_batch[];.qt.qetl.job.stream.fx_fill[`EURUSD;1;1.085;3e5];.qt.qetl.job.stream.crypto_fill[`$"BTC-USDT";1;62000f;0.5])];
    .qpipe.job.fx_positions.on_batch[`executions;execs];
    .qpipe.job.posbook.on_batch[`executions;execs];
    exposure:exec sum base_qty by sym from .qpipe.job.fx_positions.positions;
    pnl:exec sym!qty from .qpipe.job.posbook.book;
    .qunit.assertEquals[asc key exposure;asc key pnl;"the same instruments in both"];
    .qt.support.assertApprox[exposure key pnl;value pnl;1e-9;
        "and the same net quantity: 850k EURUSD (600k london, 250k newyork) plus 300k unbooked, half a bitcoin"];
    .qt.support.assertApprox[.qpipe.job.fx_positions.positions[`EURUSD``]`base_qty;3e5;1e-9;
        "the trades fill, which has no book, is held under null dimensions"]};

.qt.qetl.job.stream.test_positions_accumulate_across_batches:{[t]
    .qt.qetl.job.stream.reset[];
    .qt.qetl.job.stream.to_fx_positions[.qt.qetl.job.stream.orders_batch[]];
    .qt.qetl.job.stream.to_fx_positions[([] time:enlist .qt.qetl.job.stream.d 9; order_id:enlist 9;
        sym:enlist `EURUSD; book:enlist `london; product:enlist `spot;
        side:enlist 1; size:enlist 400000f; price:enlist 1.0870;
        order_status:enlist `filled)];
    .qt.support.assertApprox[.qpipe.job.fx_positions.positions[`EURUSD`london`spot]`base_qty;1000000f;1e-9;
        "the second batch is added to the book, not substituted for it"]};

.qt.qetl.job.stream.test_the_book_changes_before_anything_is_published:{[t]
    / Orders will not be redelivered, so a failed publish must not also
    / lose them from the position - the ordering posbook established.
    .qt.qetl.job.stream.reset[];
    .qt.qetl.job.stream.to_fx_positions[.qt.qetl.job.stream.orders_batch[]];
    .qunit.assertEmpty[.qt.qetl.job.stream.published;"the batch handler publishes nothing at all"];
    .qunit.assertEquals[count .qpipe.job.fx_positions.positions;2;"while the book has already moved"]};

/ --- the snapshot ---------------------------------------------------------

.qt.qetl.job.stream.test_the_timer_publishes_the_whole_book:{[t]
    / Not just what moved: a snapshot carrying only changes would need its
    / reader to keep the rest, which is the reader building a second copy
    / of this service's state and getting it wrong on the first drop.
    .qt.qetl.job.stream.reset[];
    .qt.qetl.job.stream.to_fx_positions[.qt.qetl.job.stream.orders_batch[]];
    .qpipe.job.fx_positions.on_timer[];
    .qunit.assertEquals[(count .qt.qetl.job.stream.published;first exec tbl from .qt.qetl.job.stream.published);(1;`fx_position);
        "one publication, onto fx_position"];
    .qunit.assertEquals[count .qt.qetl.job.stream.last_rows[];2;"carrying every position, not only the one that last moved"]};

.qt.qetl.job.stream.test_the_snapshot_carries_a_break_even_rate:{[t]
    .qt.qetl.job.stream.reset[];
    .qt.qetl.job.stream.to_fx_positions[.qt.qetl.job.stream.orders_batch[]];
    .qpipe.job.fx_positions.on_timer[];
    .qt.support.assertApprox[
        first exec break_even from .qt.qetl.job.stream.last_rows[] where book=`london;650600%600000;1e-12;
        "650,600 USD paid out over 600k EUR held"]};

.qt.qetl.job.stream.test_an_empty_book_publishes_no_snapshot:{[t]
    .qt.qetl.job.stream.reset[];
    .qpipe.job.fx_positions.on_timer[];
    .qunit.assertEmpty[.qt.qetl.job.stream.published;
        "a service that has seen nothing has nothing to say, rather than an empty table every five seconds"]};

.qt.qetl.job.stream.test_the_snapshot_matches_the_declared_stack_table:{[t]
    .qt.qetl.job.stream.reset[];
    .qt.qetl.job.stream.to_fx_positions[.qt.qetl.job.stream.orders_batch[]];
    .qpipe.job.fx_positions.on_timer[];
    .qunit.assertEquals[cols .qt.qetl.job.stream.last_rows[];cols .qpipe.job.fx_positions.fx_position;
        "the published columns are the job's declared output shape"]};

/ --- limits ---------------------------------------------------------------

.qt.qetl.job.stream.mk_limits:{[]
    ([] sym:enlist `EURUSD; book:enlist `london; product:enlist `spot;
        metric:enlist `base_qty; cap:enlist 100000f; severity:enlist `hard)}

.qt.qetl.job.stream.test_no_limits_means_no_breaches:{[t]
    / A service with no limits reports positions and polices nothing,
    / which is a legitimate way to run and better than inventing caps.
    .qt.qetl.job.stream.reset[];
    .qt.qetl.job.stream.to_fx_positions[.qt.qetl.job.stream.orders_batch[]];
    .qpipe.job.fx_positions.on_timer[];
    .qunit.assertEquals[distinct exec tbl from .qt.qetl.job.stream.published;enlist `fx_position;
        "the snapshot goes out and nothing else"]};

.qt.qetl.job.stream.test_a_breached_limit_is_published:{[t]
    .qt.qetl.job.stream.reset[];
    .qpipe.job.fx_positions.load_limits .qt.qetl.job.stream.mk_limits[];
    .qt.qetl.job.stream.to_fx_positions[.qt.qetl.job.stream.orders_batch[]];
    .qpipe.job.fx_positions.on_timer[];
    .qunit.assertEquals[asc exec tbl from .qt.qetl.job.stream.published;`s#`fx_limit_breach`fx_position;
        "the snapshot and the breach both go out"];
    breach:first first exec rows from .qt.qetl.job.stream.published where tbl=`fx_limit_breach;
    .qt.support.assertApprox[first breach`utilisation;6f;1e-9;"600k against a 100k cap is six times the limit"]};

/ A cap set as a long, by load_limits or a plain assignment: the plant contract withheld the breach (cap is a float there), so nobody was told.
.qt.qetl.job.stream.test_a_breach_of_a_cap_set_as_a_long_is_published:{[t]
    .qt.qetl.job.stream.reset[];
    .qpipe.job.fx_positions.load_limits update cap:100000 from .qt.qetl.job.stream.mk_limits[];
    .qt.qetl.job.stream.to_fx_positions[.qt.qetl.job.stream.orders_batch[]];
    .qpipe.job.fx_positions.on_timer[];
    .qunit.assertTrue[`fx_limit_breach in exec tbl from .qt.qetl.job.stream.published;"the breach is not withheld"];
    breach:first first exec rows from .qt.qetl.job.stream.published where tbl=`fx_limit_breach;
    .qunit.assertEquals[first breach`cap;100000f;"and its cap is the plant's float"];
    / two caps of two types are a general column, the long one's and the float one's alike
    .qt.qetl.job.stream.reset[];
    two:raze 2#enlist .qt.qetl.job.stream.mk_limits[];
    .qpipe.job.fx_positions.load_limits update metric:`base_qty`quote_qty, cap:(100000;100000f) from two;
    .qt.qetl.job.stream.to_fx_positions[.qt.qetl.job.stream.orders_batch[]];
    .qpipe.job.fx_positions.on_timer[];
    mixed:first first exec rows from .qt.qetl.job.stream.published where tbl=`fx_limit_breach;
    .qunit.assertEquals[mixed`cap;100000 100000f;"a column of mixed types publishes every breach"]};

.qt.qetl.job.stream.test_a_standing_breach_does_not_republish_every_tick:{[t]
    / A breach is a state, not an event: without throttling the desk gets
    / one alert per timer tick until someone trades out of the position.
    .qt.qetl.job.stream.reset[];
    .qpipe.job.fx_positions.load_limits .qt.qetl.job.stream.mk_limits[];
    .qt.qetl.job.stream.to_fx_positions[.qt.qetl.job.stream.orders_batch[]];
    .qpipe.job.fx_positions.on_timer[];
    `.qt.qetl.job.stream.published set 0#.qt.qetl.job.stream.published;
    .qpipe.job.fx_positions.on_timer[];
    .qunit.assertEquals[exec tbl from .qt.qetl.job.stream.published;enlist `fx_position;
        "the second tick republishes the book but not the breach"]};

.qt.qetl.job.stream.test_a_position_that_moves_further_over_is_still_one_breach:{[t]
    .qt.qetl.job.stream.reset[];
    .qpipe.job.fx_positions.load_limits .qt.qetl.job.stream.mk_limits[];
    .qt.qetl.job.stream.to_fx_positions[.qt.qetl.job.stream.orders_batch[]];
    .qpipe.job.fx_positions.on_timer[];
    `.qt.qetl.job.stream.published set 0#.qt.qetl.job.stream.published;
    .qt.qetl.job.stream.to_fx_positions[([] time:enlist .qt.qetl.job.stream.d 9; order_id:enlist 9;
        sym:enlist `EURUSD; book:enlist `london; product:enlist `spot;
        side:enlist 1; size:enlist 2000000f; price:enlist 1.0870;
        order_status:enlist `filled)];
    .qpipe.job.fx_positions.on_timer[];
    .qunit.assertEquals[exec tbl from .qt.qetl.job.stream.published;enlist `fx_position;
        "the identity is the scope and the metric, never the observed value, so a worsening breach is the same breach"]};

.qt.qetl.job.stream.test_a_malformed_limits_table_is_refused_at_load:{[t]
    .qt.qetl.job.stream.reset[];
    .qunit.assertThrows[.qpipe.job.fx_positions.load_limits;
        ([] sym:enlist `EURUSD; metric:enlist `base_qty; cap:enlist -1f);
        "*must be positive*";
        "a limits table that polices nothing is indistinguishable from a quiet day, so it is refused where it is loaded"]};

.qt.qetl.job.stream.test_a_limit_scoped_on_a_non_dimension_is_refused_at_load:{[t]
    / .qf.port cannot catch this - it is never told which columns are meant
    / to be scope, so a stray one silently becomes scope and the limit
    / matches nothing. The job knows its own dimensions, so it can.
    .qt.qetl.job.stream.reset[];
    .qunit.assertThrows[.qpipe.job.fx_positions.load_limits;
        ([] sym:enlist `EURUSD; book:enlist `london; product:enlist `spot;
            base_qty:enlist 1e6; metric:enlist `base_qty; cap:enlist 1f);
        "*is not a dimension of this book*";
        "a limits table carrying an extra column would police nothing, and would look exactly like a quiet day"]};

.qt.qetl.job.stream.test_fresh_breaches_is_decidable_without_a_timer:{[t]
    .qt.qetl.job.stream.reset[];
    .qpipe.job.fx_positions.load_limits .qt.qetl.job.stream.mk_limits[];
    .qt.qetl.job.stream.to_fx_positions[.qt.qetl.job.stream.orders_batch[]];
    .qunit.assertEquals[count .qpipe.job.fx_positions.fresh_breaches .qt.qetl.job.stream.d 0;1;"the first evaluation alerts"];
    .qunit.assertEmpty[.qpipe.job.fx_positions.fresh_breaches .qt.qetl.job.stream.d 1;"a second, a second later, does not"];
    .qunit.assertEquals[count .qpipe.job.fx_positions.fresh_breaches .qt.qetl.job.stream.d 600;1;
        "and once the throttle period has passed it does again"]};

/ A breach row as the plant logs it: what fx_positions published, with the
/ plant's `time` in front.
.qt.qetl.job.stream.logged_breach:{[tm;s;m]
    ([] time:enlist tm; sym:enlist s; book:enlist `london; product:enlist `spot; metric:enlist m;
        observed:enlist 6e5; cap:enlist 1e5; severity:enlist `hard; utilisation:enlist 6f)}

/ Replay `batches` into fx_positions' on_batch as a restart does.
.qt.qetl.job.stream.replay_fx:{[batches]
    `.qetl.job.stream.replaying set 1b;
    r:@[{[b] .qpipe.job.fx_positions.on_batch ./: b; 1b};batches;{x}];
    `.qetl.job.stream.replaying set 0b;
    if[not 1b~r; 'r]}

.qt.qetl.job.stream.test_a_restart_does_not_republish_a_breach_inside_its_period:{[t]
    / #1197: the throttle was in memory only, so a restarted fx_positions
    / published every standing breach again on its first tick.
    .qt.qetl.job.stream.reset[];
    .qpipe.job.fx_positions.load_limits .qt.qetl.job.stream.mk_limits[];
    .qt.qetl.job.stream.to_fx_positions[.qt.qetl.job.stream.orders_batch[]];
    pub:.qt.qetl.job.stream.d[0];
    .qunit.assertEquals[count .qpipe.job.fx_positions.fresh_breaches pub;1;"live, the breach publishes"];
    / the restart: state is lost, then the log is replayed - the fill, and the breach as published
    .qetl.job.stream.reset `fx_positions;
    .qpipe.job.fx_positions.load_limits .qt.qetl.job.stream.mk_limits[];
    .qunit.assertEmpty[.qpipe.job.fx_positions.alerts;"a restart starts with no throttle state"];
    .qt.qetl.job.stream.replay_fx[((`executions;`time xcols update time:pub from .qetl.job.stream.normalizer.normalize[`executions;`orders;.qt.qetl.job.stream.orders_batch[]]);
               (`fx_limit_breach;.qt.qetl.job.stream.logged_breach[pub;`EURUSD;`base_qty]))];
    .qunit.assertEmpty[.qpipe.job.fx_positions.fresh_breaches pub+0D00:01;
        "a minute after it was published, the standing breach is not published again"];
    .qunit.assertEmpty[.qpipe.job.fx_positions.fresh_breaches pub+0D00:04:59;"nor just inside the period"];
    .qunit.assertEquals[count .qpipe.job.fx_positions.fresh_breaches pub+0D00:05;1;
        "and it reminds once the period has passed, as it would have without the restart"]};

.qt.qetl.job.stream.test_a_new_breach_after_a_restart_still_publishes_at_once:{[t]
    .qt.qetl.job.stream.reset[];
    .qpipe.job.fx_positions.load_limits .qt.qetl.job.stream.mk_limits[];
    .qt.qetl.job.stream.to_fx_positions[.qt.qetl.job.stream.orders_batch[]];
    / the log holds a breach of a DIFFERENT metric only: this one is new
    .qt.qetl.job.stream.replay_fx[enlist (`fx_limit_breach;.qt.qetl.job.stream.logged_breach[.qt.qetl.job.stream.d[0];`EURUSD;`quote_qty])];
    .qunit.assertEquals[count .qpipe.job.fx_positions.fresh_breaches .qt.qetl.job.stream.d 60;1;
        "a breach the log does not hold publishes immediately"]};

.qt.qetl.job.stream.test_the_job_s_own_live_echo_does_not_move_its_throttle:{[t]
    .qt.qetl.job.stream.reset[];
    .qpipe.job.fx_positions.on_batch[`fx_limit_breach;.qt.qetl.job.stream.logged_breach[.qt.qetl.job.stream.d[0];`EURUSD;`base_qty]];
    .qunit.assertEmpty[.qpipe.job.fx_positions.alerts;"live, the throttle already knows what it published"]};

.qt.qetl.job.stream.test_restoring_the_throttle_keeps_the_newest_time_per_identity:{[t]
    .qt.qetl.job.stream.reset[];
    rows:.qt.qetl.job.stream.logged_breach[.qt.qetl.job.stream.d[0];`EURUSD;`base_qty],.qt.qetl.job.stream.logged_breach[.qt.qetl.job.stream.d[30];`EURUSD;`base_qty],.qt.qetl.job.stream.logged_breach[.qt.qetl.job.stream.d[10];`EURUSD;`quote_qty];
    .qt.qetl.job.stream.replay_fx[enlist (`fx_limit_breach;rows)];
    a:.qpipe.job.fx_positions.alerts;
    .qunit.assertEquals[count a;2;"one entry per (scope, metric)"];
    .qunit.assertEquals[asc value a;asc (.qt.qetl.job.stream.d[30];.qt.qetl.job.stream.d[10]);"each at its newest time"]};

.qt.qetl.job.stream.test_fx_positions_declares_that_its_throttle_is_rebuilt_by_replay:{[t]
    dc:.qetl.job.stream.def `fx_positions;
    .qunit.assertEquals[dc`restore_from;enlist `fx_limit_breach;"it replays its own breaches"];
    .qunit.assertTrue[`alerts in dc`state;"the throttle is declared state"];
    .qunit.assertTrue[(dc`replay) and not `ephemeral in key dc;"recovered by replay, not ephemeral"]};

/ Two books each long 600k EURUSD - 1.2mm across the desk.
.qt.qetl.job.stream.two_books:{[]
    ([] time:.qt.qetl.job.stream.d[1 2]; order_id:1 2; sym:`EURUSD`EURUSD; book:`london`newyork;
        product:`spot`spot; side:1 1; size:600000 600000f; price:1.0850 1.0850;
        order_status:`filled`filled)}

.qt.qetl.job.stream.test_a_limit_on_a_total_is_compared_with_the_total:{[t]
    / #733: a cap scoped on sym alone was compared with each (sym, book,
    / product) position, so 600k in each of two books passed a 1mm cap.
    .qt.qetl.job.stream.reset[];
    .qpipe.job.fx_positions.load_limits ([] sym:enlist `EURUSD; metric:enlist `base_qty; cap:enlist 1000000f);
    .qt.qetl.job.stream.to_fx_positions[.qt.qetl.job.stream.two_books[]];
    b:.qpipe.job.fx_positions.fresh_breaches .qt.qetl.job.stream.d 0;
    .qunit.assertEquals[count b;1;"1.2mm across both books is over a 1mm cap on the pair"];
    .qt.support.assertApprox[first b`observed;1200000f;1e-9;"observed is the pair's total"];
    .qunit.assertEquals[first each b`book`product;``;"a breach of a total names no book or product"]};

.qt.qetl.job.stream.test_a_breach_of_a_total_is_published:{[t]
    .qt.qetl.job.stream.reset[];
    .qpipe.job.fx_positions.load_limits ([] sym:enlist `EURUSD; metric:enlist `base_qty; cap:enlist 1000000f);
    .qt.qetl.job.stream.to_fx_positions[.qt.qetl.job.stream.two_books[]];
    .qpipe.job.fx_positions.on_timer[];
    .qunit.assertEquals[asc exec tbl from .qt.qetl.job.stream.published;`s#`fx_limit_breach`fx_position;
        "fx_limit_breach takes a total's breach in its usual shape"]};

.qt.qetl.job.stream.test_a_null_scope_value_is_refused_at_load:{[t]
    / A null book matches no position: the cap would police nothing.
    .qt.qetl.job.stream.reset[];
    .qunit.assertThrows[.qpipe.job.fx_positions.load_limits;
        ([] sym:enlist `EURUSD; book:enlist `; product:enlist `spot; metric:enlist `base_qty; cap:enlist 1e6);
        "*book is null on some limit*";
        "to cap the total across books, the book column is left out"]};

/ London long 1mm EURUSD at 1.10 and short 1mm USDJPY at 150: EUR +1mm,
/ USD -1mm (bought, then sold), JPY +150mm.
.qt.qetl.job.stream.two_pairs:{[]
    ([] time:.qt.qetl.job.stream.d[1 2]; order_id:1 2; sym:`EURUSD`USDJPY; book:`london`london;
        product:`spot`spot; side:1 -1; size:1000000 1000000f; price:1.10 150f;
        order_status:`filled`filled)}

.qt.qetl.job.stream.test_a_limit_with_no_sym_is_refused_at_load:{[t]
    / #1260: base_qty is in each pair's base currency and quote_qty in its
    / quote currency, so a scope without sym summed EUR with USD and USD
    / with JPY. A 500k book cap on base_qty saw 1mm EUR - 1mm USD = 0 and
    / passed two genuine breaches; a 5mm cap on quote_qty saw a figure
    / that was mostly JPY. The job holds no rates to revalue with, so the
    / limit is refused rather than compared with a meaningless number.
    .qt.qetl.job.stream.reset[];
    .qt.qetl.job.stream.to_fx_positions[.qt.qetl.job.stream.two_pairs[]];
    .qunit.assertThrows[.qpipe.job.fx_positions.load_limits;
        ([] book:`london`london; metric:`base_qty`quote_qty; cap:500000 5000000f; severity:`hard`hard);
        "load_limits: a limit without sym*";
        "a book cap would add base quantities across currencies"];
    .qunit.assertThrows[.qpipe.job.fx_positions.load_limits;
        ([] product:enlist `spot; metric:enlist `base_qty; cap:enlist 500000f);
        "load_limits: a limit without sym*";
        "so would a product cap"];
    .qunit.assertEmpty[.qpipe.job.fx_positions.limits;"nothing is loaded from a refused table"]};

.qt.qetl.job.stream.test_a_limit_with_sym_and_book_still_polices_each_pair:{[t]
    / The refusal is about sym, not about book: the same desk caps written
    / per pair are one currency each and police as before.
    .qt.qetl.job.stream.reset[];
    .qpipe.job.fx_positions.load_limits ([] sym:`EURUSD`USDJPY; book:`london`london;
        metric:`base_qty`base_qty; cap:500000 500000f);
    .qt.qetl.job.stream.to_fx_positions[.qt.qetl.job.stream.two_pairs[]];
    b:.qpipe.job.fx_positions.fresh_breaches .qt.qetl.job.stream.d 0;
    .qunit.assertEquals[asc b`sym;`s#`EURUSD`USDJPY;"EUR +1mm and USD -1mm each breach their own cap"];
    .qunit.assertEquals[distinct b`product;enlist `;"rolled up across products, as scoped"]};

/ --- starting a job: .qetl.job.stream.start ------------------------------

/ A transport that delivers `replayed` - a list of (table; rows) - as the
/ day's log when asked to replay, and records what it was asked. The live
/ handler it was given is kept, so a test can send a batch after start.
.qt.qetl.job.stream.started:()!()
.qt.qetl.job.stream.fake_transport:{[job;replayed]
    / recovery:0b - a fake that replays one log has no earlier days to give (#1220)
    `connect`publisher`subscribe`timer`recovery!(
        {[] };
        / A projection still owed its one argument: start calls publisher[].
        {[job;unused] .qt.qetl.job.stream.recorder job}[job];
        {[replayed;tbls;h;replay]
            `.qt.qetl.job.stream.started set `tbls`replay`seen_replaying!(tbls;replay;());
            if[replay;
                {[h;m] .qt.qetl.job.stream.started[`seen_replaying],:.qetl.job.stream.replaying; h . m}[h] each replayed];
            `.qt.qetl.job.stream.live set h;}[replayed];
        {[n;p;f] };
        0b)}

/ The bug this fixes: a restarted posbook1 started its book flat, so the next
/ fill published a position as if it were the first of the day.
.qt.qetl.job.stream.test_a_replaying_job_rebuilds_its_state_without_publishing_it_again:{[t]
    .qt.qetl.job.stream.reset[];
    / posbook marks to market_data's level-0 mid since #703 (no marks normalizer)
    replayed:((`market_data;.qt.qetl.job.stream.a_book[`EURUSD;1.104]);
         (`executions;.qt.qetl.job.stream.an_execution[.qt.qetl.job.stream.d[0];`EURUSD;1;1.1;1e6]);
         (`executions;.qt.qetl.job.stream.an_execution[.qt.qetl.job.stream.d[1];`EURUSD;1;1.11;1e6]));
    .qetl.job.stream.start[`posbook;.qt.qetl.job.stream.fake_transport[`posbook;replayed]];
    .qunit.assertEquals[count .qt.qetl.job.stream.published;0;"what the replay recomputed was published before the restart"];
    .qunit.assertEquals[exec qty from 0!.qpipe.job.posbook.book;enlist 2e6;"the book is back"];
    .qunit.assertEquals[(.qt.qetl.job.stream.started`replay;all .qt.qetl.job.stream.started`seen_replaying;.qetl.job.stream.replaying);(1b;1b;0b);
        "replay was asked for, `replaying` was set throughout it, and cleared after"];
    .qt.qetl.job.stream.live[`executions;.qt.qetl.job.stream.an_execution[.qt.qetl.job.stream.d[2];`EURUSD;-1;1.12;5e5]];
    .qunit.assertEquals[exec qty from .qt.qetl.job.stream.last_rows[];enlist 1.5e6;
        "the first live fill builds on the rebuilt book - not -500k from flat"]};

.qt.qetl.job.stream.test_a_job_that_does_not_replay_is_not_asked_to:{[t]
    .qt.qetl.job.stream.reset[];
    .qetl.job.stream.start[`crypto_markout;.qt.qetl.job.stream.fake_transport[`crypto_markout;()]];
    .qunit.assertEquals[.qt.qetl.job.stream.started`replay;0b;"replay is opt-in"]};

/ Publish has to be wired before subscribing: a replay delivers batches
/ during the subscribe call, and a job that publishes from one must not hit
/ the unwired stub (run_stream.q's recovery used to, for exactly that reason).
.qt.qetl.job.stream.test_publish_is_wired_before_the_subscription_delivers:{[t]
    .qt.qetl.job.stream.reset[];
    .qpipe.job.posbook.publish:.qetl.job.stream.unwired `posbook;
    .qetl.job.stream.start[`posbook;.qt.qetl.job.stream.fake_transport[`posbook;()]];
    .qt.qetl.job.stream.live[`executions;.qt.qetl.job.stream.an_execution[.qt.qetl.job.stream.d[0];`EURUSD;1;1.1;1e6]];
    .qunit.assertEquals[count .qt.qetl.job.stream.published;1;"the live batch published through the transport"]};

/ outputs may be empty, "for a job that keeps its output local" - and such a
/ job has no publish to define, which start read to mute it for the replay
/ and threw its bare name (#2899).
.qt.qetl.job.stream.test_a_subscriber_with_no_outputs_and_no_publish_starts:{[t]
    .qt.support.save_stream_jobs[`.qt.qetl.job.stream.sink];
    `.qpipe.job.sj_sink.book set ([] sym:`symbol$(); qty:`float$());
    .qetl.job.stream.define[`sj_sink;`procname`subscribe_to`outputs`on_batch`replay`state!(
        `sjsink1;enlist `executions;`symbol$();{[t;x] `.qpipe.job.sj_sink.book insert select sym, qty:size from x};1b;enlist `book)];
    replayed:enlist (`executions;.qt.qetl.job.stream.an_execution[.qt.qetl.job.stream.d[0];`EURUSD;1;1.1;1e6]);
    r:@[{.qetl.job.stream.start[`sj_sink;x]; ""};.qt.qetl.job.stream.fake_transport[`sj_sink;replayed];{[e] e}];
    book:.qpipe.job.sj_sink.book;
    up:`sj_sink in .qetl.job.stream.running;
    `.qetl.job.stream.running set .qetl.job.stream.running except `sj_sink;
    .qt.support.restore_stream_jobs[`.qt.qetl.job.stream.sink];
    .qunit.assertEquals[r;"";"start does not throw for a job with no publish"];
    .qunit.assertTrue[up;"the job is running"];
    .qunit.assertEquals[exec qty from book;enlist 1e6;"and its replay rebuilt its state"]};

/ A job subscribing to nothing (every polling feed, every timer-only job) got
/ no uptime session and no beat, so its health file was never written; and a
/ timer tick that threw was counted nowhere, so a feed failing every tick read
/ ok 0 failed 0 (#2896).
.qt.qetl.job.stream.test_a_job_that_subscribes_to_nothing_beats_and_counts_a_failing_tick:{[t]
    .qt.support.save_stream_jobs[`.qt.qetl.job.stream.feedhealth];
    .qetl.job.stream.define[`sj_feed_health;`procname`subscribe_to`outputs`period`on_timer!(
        `sjfeedhealth1;`symbol$();`symbol$();0D00:00:01;{[] '"upstream 500"})];
    `.qt.qetl.job.stream.timers set (`symbol$())!();
    tr:`connect`publisher`subscribe`timer!({[] };{[] {[t;x] count x}};{[tbls;h;replay] };{[n;p;f] .qt.qetl.job.stream.timers[n]:f;});
    before:.qetl.stream_health.of[`sj_feed_health]`failed;
    .qetl.job.stream.start[`sj_feed_health;tr];
    tick:@[.qt.qetl.job.stream.timers`sj_feed_health;::;{[e] e}];
    h:.qetl.stream_health.of`sj_feed_health;
    .qetl.uptime.beat[];
    file:hsym `$.qetl.status.status_dir[],"/stream_health_sj_feed_health.txt";
    got:$[()~key file; ()!(); .j.k first read0 file];
    `.qetl.job.stream.running set .qetl.job.stream.running except `sj_feed_health;
    .qt.support.restore_stream_jobs[`.qt.qetl.job.stream.feedhealth];
    .qunit.assertTrue[`sj_feed_health_uptime in key .qt.qetl.job.stream.timers;"the job's uptime is beaten"];
    .qunit.assertEquals[tick;"upstream 500";"a tick that throws still throws, for the runner to log"];
    .qunit.assertEquals[(h`failed;h`last_error);(before+1;"upstream 500");"and is counted, with why"];
    .qunit.assertEquals[got`failing;1b;"so the health file uqs status reads says failing"]};

.qt.qetl.job.stream.test_a_transport_missing_a_step_is_refused:{[t]
    .qunit.assertThrows[.qetl.job.stream.start[`posbook;];`connect`publisher!({[] };{[] });
        "start: the transport is missing subscribe, timer";"named, before anything connects"]};

.qt.qetl.job.stream.test_restore_tables_are_subscribed_but_are_not_inputs:{[t]
    .qunit.assertEquals[.qetl.job.stream.subscriptions `kafka_flow;`kafka_message`client_flow`kafka_dead_letter;
        "kafka_flow reads its own output back, to restore what it has handled"];
    .qetl.dag.adopt_all[];
    .qunit.assertEquals[(.qetl.dag.def `kafka_flow)`inputs;enlist `kafka_message;
        "but the graph sees only its input, so it draws no cycle"]};

.qt.qetl.job.stream.test_restore_declarations_are_refused_without_a_replay:{[t]
    base:`procname`subscribe_to`outputs`on_batch!(`sjrestoreprobe1;enlist `quote;`symbol$();{[t;x]});
    .qunit.assertThrows[.qetl.job.stream.define[`sj_restore_probe;];base,enlist[`restore_from]!enlist enlist `quote;
        "*restore_from without replay 1b*";"restore tables are read only by a replay"];
    .qunit.assertThrows[.qetl.job.stream.define[`sj_restore_probe;];base,enlist[`on_replayed]!enlist {[] };
        "*on_replayed without replay 1b*";"so is on_replayed called only after one"];
    .qunit.assertThrows[.qetl.job.stream.define[`sj_restore_probe;];base,enlist[`replay]!enlist 1;
        "*replay must be a boolean*";"and replay is 1b or 0b"]};

/ #2657: define stores the declaration normalised, so a reader indexes the key. Keys whose
/ absence is not a value (carry, check) stay absent.
.qt.qetl.job.stream.test_define_stores_the_optional_defaults:{[t]
    .qt.support.save_stream_jobs[`.qt.qetl.job.stream];
    .qetl.job.stream.define[`sj_defaults_probe;`procname`subscribe_to`outputs`on_batch!(`sjdefaultsprobe1;enlist `quote;`symbol$();{[t;x]})];
    d:.qetl.job.stream.def `sj_defaults_probe;
    .qt.support.restore_stream_jobs[`.qt.qetl.job.stream];
    .qunit.assertEquals[d[`replay`restore_from`on_fail`transform];(0b;`symbol$();`;`);"every defaulted key is present with its default"];
    .qunit.assertFalse[any `carry`check in key d;"a key whose absence means 'none' is not given a value"]};

/ --- a publish check (#944) -----------------------------------------------

/ A job whose rows are positive numbers; its check names the row index of
/ every negative one, in the bounded worker's failure shape plus `row`.
.qt.qetl.job.stream.neg_check:{[x]
    bad:where x[`v]<0;
    ([] check:count[bad]#`negative; status:count[bad]#`bad; detail:count[bad]#enlist "negative"; row:bad)}

.qt.qetl.job.stream.check_probe:{[name;procname;mode;chk]
    / A feed with one output that is no plant table, so the output-contract suite has nothing to drive.
    .qetl.job.stream.define[name;`procname`subscribe_to`outputs`period`on_timer`check`on_fail!(
        procname;`symbol$();enlist `probe_out;0D00:00:01;{[] };chk;mode)];
    .qt.qetl.job.stream.reset[];
    .qetl.job.stream.wire[name;.qt.qetl.job.stream.recorder[name]];
    ` sv (.qetl.job.stream.namespace name),`publish}

/ The probes are feeds that declare probe_out, and the job-output contracts drive
/ every registered publishing feed: forget them once this suite is done.
.qt.qetl.job.stream.afterNamespace_forget_check_probes:{[]
    probes:j where {[j] (enlist `probe_out)~(),.qetl.job.stream.def[j]`outputs} each j:.qetl.job.stream.defined[];
    {[nm] `.qetl.job.stream.procnames set (key[.qetl.job.stream.procnames] where nm=value .qetl.job.stream.procnames) _ .qetl.job.stream.procnames;
        `.qetl.job.stream.jobs set (enlist nm) _ .qetl.job.stream.jobs;
        `.qetl.job.stream.initial set (enlist nm) _ .qetl.job.stream.initial} each probes;}

.qt.qetl.job.stream.test_a_passing_batch_publishes_whole_and_counts_nothing:{[t]
    pub:.qt.qetl.job.stream.check_probe[`sj_check_pass;`sjcheckpass1;`drop;.qt.qetl.job.stream.neg_check];
    before:.qetl.stream_health.of[`sj_check_pass]`failed;
    (get pub)[`probe_out;([] v:1 2 3)];
    .qunit.assertEquals[first first exec rows from .qt.qetl.job.stream.published;([] v:1 2 3);"every row published"];
    .qunit.assertEquals[.qetl.stream_health.of[`sj_check_pass]`failed;before;"no failure counted"]};

.qt.qetl.job.stream.test_drop_publishes_the_clean_rows_and_withholds_the_bad:{[t]
    pub:.qt.qetl.job.stream.check_probe[`sj_check_drop;`sjcheckdrop1;`drop;.qt.qetl.job.stream.neg_check];
    (get pub)[`probe_out;([] v:1 -2 3 -4)];
    .qunit.assertEquals[first first exec rows from .qt.qetl.job.stream.published;([] v:1 3);"only the clean rows went out"];
    h:.qetl.stream_health.of`sj_check_drop;
    .qunit.assertEquals[h`failed;1;"the batch is counted as failed, so the job reads failing"];
    .qunit.assertEquals[h`last_error;"check failed: 2 failure(s)";"and the reason is kept"]};

/ A check that numbers rows from 1, or from another table, names a row the
/ batch does not have: drop published every row, the bad one among them,
/ while the log and the health count said one was withheld (#2860).
.qt.qetl.job.stream.test_drop_withholds_the_whole_batch_when_a_failure_names_a_row_outside_it:{[t]
    chk:{[x] ([] check:enlist `probe; status:enlist `fail; detail:enlist "row 7"; row:enlist 7)};
    pub:.qt.qetl.job.stream.check_probe[`sj_check_range;`sjcheckrange1;`drop;chk];
    lines:.qt.qetl.job.stream.logged[`sj_check_range;{[pub;x] (get pub)[`probe_out;([] v:1 2 3)]}[pub]];
    fields:last first lines where "publish check withheld rows"~/:lines[;1];
    .qunit.assertEquals[count .qt.qetl.job.stream.published;0;"no row is published: which one the check meant cannot be told"];
    .qunit.assertEquals[fields`withheld;3;"and the log says all three were withheld"];
    .qunit.assertTrue[((.qetl.stream_health.of`sj_check_range)`last_error) like "*outside the batch*";"saying why the whole batch was"]};

.qt.qetl.job.stream.test_hold_withholds_the_whole_batch:{[t]
    pub:.qt.qetl.job.stream.check_probe[`sj_check_hold;`sjcheckhold1;`hold;.qt.qetl.job.stream.neg_check];
    (get pub)[`probe_out;([] v:1 -2 3)];
    .qunit.assertEquals[count .qt.qetl.job.stream.published;0;"nothing published, clean rows included"];
    .qunit.assertEquals[(.qetl.stream_health.of`sj_check_hold)`failed;1;"counted as failed"]};

.qt.qetl.job.stream.core_total:{[jb;nm;it] exec sum total from .qetl.metrics.state where job=jb,name=nm,item=it}

.qt.qetl.job.stream.test_the_framework_counts_a_streaming_jobs_rows_in_out_and_refused_with_no_job_code:{[t]
    .qt.qetl.job.stream.check_probe[`sj_core_counts;`sjcorecounts1;`drop;.qt.qetl.job.stream.neg_check];
    g:.qt.qetl.job.stream.core_total[`sj_core_counts];
    .qetl.job.stream.guarded[`sj_core_counts;{[t;x] (get `.qpipe.job.sj_core_counts.publish)[`probe_out;x]};`probe_in;([] time:5#.z.p-0D00:00:02; v:1 -2 3 -4 5)];
    .qunit.assertEquals[(g[`rows_in;`];g[`batches;`];g[`rows_out;`];g[`rows_refused;`check]);5 1 3 2f;"5 in, 3 out, 2 refused for the check"];
    .qunit.assertTrue[g[`lag_seconds;`]>=2f;"the lag of the newest row"];
    .qunit.assertTrue[g[`last_beat;`]>0f;"a beat"]};

.qt.qetl.job.stream.test_a_jobs_metrics_key_registers_its_own_series:{[t]
    .qetl.job.stream.define[`sj_own_metrics;`procname`subscribe_to`outputs`period`on_timer`metrics!(
        `sjownmetrics1;`symbol$();enlist `probe_out;0D00:00:01;{[] };enlist[`sj_widgets]!enlist `kind`unit`about!(`counter;`widgets;"widgets made"))];
    .qunit.assertEquals[.qetl.metrics.inc[`sj_own_metrics;`sj_widgets;3];3f;"the job counts its own series"];
    .qunit.assertThrows[{.qetl.metrics.inc[`other_job;`sj_widgets;1]};();"metrics: `sj_widgets is not declared*";"another job may not"];
    .qunit.assertThrows[{.qetl.job.stream.define[`sj_bad_metrics;x]};`procname`subscribe_to`outputs`period`on_timer`metrics!(
        `sjbadmetrics1;`symbol$();enlist `probe_out;0D00:00:01;{[] };enlist[`m]!enlist `kind`unit!(`counter;`rows));"*needs a dict of kind, unit and about";"a malformed spec is refused at define"]};

/ The withheld-batch log names at most five failures, never more than there
/ are (#2378): `5#f` on one failure cycled it into five identical rows, and
/ `300#` cycled the short text it gave.
.qt.qetl.job.stream.test_the_withheld_log_names_one_failure_once:{[t]
    pub:.qt.qetl.job.stream.check_probe[`sj_check_one;`sjcheckone1;`hold;.qt.qetl.job.stream.neg_check];
    lines:.qt.qetl.job.stream.logged[`sj_check_one;{[pub;x] (get pub)[`probe_out;([] v:1 -2 3)]}[pub]];
    fields:last first lines where "publish check withheld rows"~/:lines[;1];
    .qunit.assertEquals[fields`failures;.Q.s1 .qt.qetl.job.stream.neg_check[([] v:1 -2 3)];
        "the one failing row, described once"]};

/ A check that accepts the dict and column-list batch shapes a publisher takes.
.qt.qetl.job.stream.shape_check:{[x] v:$[99h=type x; x`v; 98h=type x; x`v; x 1]; bad:where (),v<0;
    ([] check:count[bad]#`negative; status:count[bad]#`bad; detail:count[bad]#enlist "negative")}

.qt.qetl.job.stream.shape_batches:{[name;procname;mode]
    pub:.qt.qetl.job.stream.check_probe[name;procname;mode;.qt.qetl.job.stream.shape_check];
    (get pub)[`probe_out;`sym`v!(`a;-5)];
    (get pub)[`probe_out;(`a`b;1 -1)];
    (count .qt.qetl.job.stream.published; (.qetl.stream_health.of name)`failed)}

.qt.qetl.job.stream.test_a_failing_dict_or_column_list_batch_is_withheld_under_hold:{[t]
    r:.qt.qetl.job.stream.shape_batches[`sj_check_shape_hold;`sjcheckshapehold1;`hold];
    .qunit.assertEquals[r 0;0;"nothing of a failing dict row or column list is published under hold"];
    .qunit.assertEquals[r 1;2;"both are counted as failed"]};

.qt.qetl.job.stream.test_a_failing_dict_or_column_list_batch_is_withheld_whole_under_drop:{[t]
    r:.qt.qetl.job.stream.shape_batches[`sj_check_shape_drop;`sjcheckshapedrop1;`drop];
    .qunit.assertEquals[r 0;0;"drop has no clean subset to rebuild for a non-table batch, so it is withheld"];
    .qunit.assertEquals[r 1;2;"both are counted as failed"];
    (get ` sv (.qetl.job.stream.namespace `sj_check_shape_drop),`publish)[`probe_out;`sym`v!(`a;5)];
    .qunit.assertEquals[count .qt.qetl.job.stream.published;1;"a passing dict row still goes out"]};

.qt.qetl.job.stream.test_a_column_dict_of_n_rows_is_counted_as_n_and_withheld:{[t]
    / #1164: every shape is read as rows once; a dict of 3 rows is 3, not 1
    cols_dict:`sym`v!(`a`b`c;1 -1 2);
    .qunit.assertEquals[.qetl.job.stream.row_count[`probe_out;cols_dict];3;"a column -> vector dict of 3 rows"];
    .qunit.assertEquals[.qetl.job.stream.row_count[`probe_out;`sym`v!(`a;1)];1;"a dict of atoms is one row"];
    .qunit.assertEquals[.qetl.job.stream.row_count[`probe_out;(`a`b;1 -1)];2;"a column list of 2 rows"];
    .qunit.assertEquals[.qetl.job.stream.row_count[`probe_out;([] v:1 2 3 4)];4;"a table"];
    .qunit.assertEquals[.qetl.job.stream.row_count[`probe_out;`a`b!(1 2;1 2 3)];1;"a ragged dict is withheld whole as 1"];
    pub:.qt.qetl.job.stream.check_probe[`sj_check_coldict;`sjcheckcoldict1;`drop;.qt.qetl.job.stream.shape_check];
    (get pub)[`probe_out;cols_dict];
    .qunit.assertEquals[count .qt.qetl.job.stream.published;0;"the failing column dict is withheld"];
    .qunit.assertEquals[(.qetl.stream_health.of`sj_check_coldict)`failed;1;"and counted as failed"]};

.qt.qetl.job.stream.test_a_check_that_throws_publishes_nothing:{[t]
    pub:.qt.qetl.job.stream.check_probe[`sj_check_throw;`sjcheckthrow1;`drop;{[x] 'boom}];
    (get pub)[`probe_out;([] v:1 2 3)];
    .qunit.assertEquals[count .qt.qetl.job.stream.published;0;"rows nobody could vouch for are not published, even under drop"];
    h:.qetl.stream_health.of`sj_check_throw;
    .qunit.assertEquals[h`failed;1;"counted as failed"];
    .qunit.assertEquals[h`last_error;"check threw: boom";"with the check's own error"]};

.qt.qetl.job.stream.test_a_check_must_declare_what_failure_does:{[t]
    base:`procname`subscribe_to`outputs`on_batch!(`sjcheckbad1;enlist `quote;enlist `sj_check_out;{[t;x]});
    .qunit.assertThrows[.qetl.job.stream.define[`sj_check_bad;];base,enlist[`check]!enlist .qt.qetl.job.stream.neg_check;
        "*declares a check but no on_fail*";"the author decides whether bad rows hold their neighbours"];
    .qunit.assertThrows[.qetl.job.stream.define[`sj_check_bad;];base,`check`on_fail!(.qt.qetl.job.stream.neg_check;`skip);
        "*on_fail must be `drop or `hold*";"and only the two choices exist"];
    .qunit.assertThrows[.qetl.job.stream.define[`sj_check_bad;];base,enlist[`on_fail]!enlist `drop;
        "*on_fail without a check*";"on_fail alone gates nothing"]};

/ #2953: a present on_fail of the wrong type was refused as if it were missing.
.qt.qetl.job.stream.test_an_on_fail_that_is_not_one_symbol_is_refused_as_what_it_is:{[t]
    base:`procname`subscribe_to`outputs`on_batch`check!(`sjcheckbad1;enlist `quote;enlist `sj_check_out;{[t;x]};.qt.qetl.job.stream.neg_check);
    .qunit.assertThrows[.qetl.job.stream.define[`sj_check_bad;];base,enlist[`on_fail]!enlist "drop";
        "define: sj_check_bad's on_fail must be a single symbol, `drop or `hold, not \"drop\"";"a string says drop, and was called missing"];
    .qunit.assertThrows[.qetl.job.stream.define[`sj_check_bad;];base,enlist[`on_fail]!enlist `drop`hold;
        "define: sj_check_bad's on_fail must be a single symbol, `drop or `hold, not `drop`hold";"a list is not a choice"]};

/ #2953: a check sits on the publish seam outputs wire, so with none it never runs; a handler
/ publishing through such a job met an undefined name.
.qt.qetl.job.stream.test_a_check_on_a_job_with_no_outputs_is_refused:{[t]
    .qunit.assertThrows[.qetl.job.stream.define[`sj_check_none;];`procname`subscribe_to`outputs`on_batch`check`on_fail!(
            `sjchecknone1;enlist `quote;`symbol$();{[t;x]};.qt.qetl.job.stream.neg_check;`drop);
        "define: sj_check_none declares a check but no outputs*";"it would never run"]};

.qt.qetl.job.stream.test_publish_on_a_job_with_no_outputs_says_so:{[t]
    .qt.support.save_stream_jobs[`.qt.qetl.job.stream.noout];
    .qetl.job.stream.define[`sj_noout;`procname`subscribe_to`outputs`on_batch!(`sjnoout1;enlist `quote;`symbol$();{[t;x]})];
    r:.[get ` sv (.qetl.job.stream.namespace `sj_noout),`publish;(`other;());{x}];
    .qt.support.restore_stream_jobs[`.qt.qetl.job.stream.noout];
    .qunit.assertEquals[r;"publish: sj_noout declares no outputs, so nothing is wired to publish onto other - add it to the job's outputs";
        "naming the job and the fix, not the undefined name"]};

.qt.qetl.job.stream.test_market_data_declares_the_qdqc_checks:{[t]
    d:.qetl.job.stream.def`market_data;
    .qunit.assertEquals[d`check;.qpipe.job.market_data.check;"market_data's check is declared"];
    .qunit.assertEquals[d`on_fail;`drop;"one venue's bad book must not hold the others"]};

.qt.qetl.job.stream.test_market_data_check_names_crossed_rows:{[t]
    t0:2026.09.19D10:00:00.000000000;
    book:{[s;ts;b;a] ([] sym:enlist s; venue:enlist `LP_A; market:enlist `fx; source_time:enlist ts;
        bid_prices:enlist enlist b; bid_sizes:enlist enlist 1e6; ask_prices:enlist enlist a; ask_sizes:enlist enlist 1e6; clock:enlist `receipt)};
    rows:raze (book[`EURUSD;t0;1.1;1.2];book[`GBPUSD;t0;1.3;1.2];book[`USDJPY;t0-0D00:10;150.0;150.1]);
    f:.qpipe.job.market_data.check rows;
    .qunit.assertEquals[exec row from f where check=`crossed_book;enlist 1;"GBPUSD is crossed"];
    .qunit.assertEquals[2 in f`row;0b;"USDJPY ten minutes behind its batch is not withheld (#2456)"];
    .qunit.assertEquals[count .qpipe.job.market_data.check book[`EURUSD;t0;1.1;1.2];0;"a clean book passes"];
    .qunit.assertEquals[count .qpipe.job.market_data.check update bid_prices:enlist `float$(), bid_sizes:enlist `float$() from book[`EURUSD;t0;1.1;1.2];0;"an empty side is a withdrawal, not a failure"]};

/ #2456: a book's age against the newest row of its batch depended on what the
/ plant happened to deliver with it, so the same book was withheld in a
/ two-venue message and published on its own. The gate judges what a book IS;
/ how old it may be is each consumer's max_age (.qf.mkt.reference_max_age).
.qt.qetl.job.stream.test_market_data_publishes_a_book_whatever_message_carries_it:{[t]
    now:.z.p;
    cb:{[now;st;v;bid] ([] time:enlist now; source_time:enlist st; venue:enlist v; sym:enlist `$"BTC-USDT";
        bid_prices:enlist bid-0 1f; bid_sizes:enlist 1 2f; ask_prices:enlist bid+10 11f; ask_sizes:enlist 3 4f)}[now];
    a:cb[now-0D00:06;`a;62000f];
    b:cb[now;`b;62100f];
    run:{[msgs]
        `.qt.qetl.job.stream.md_pubs set ();
        .qetl.job.stream.reset `market_data;
        .qetl.job.stream.wire[`market_data;{[t;x] .qt.qetl.job.stream.md_pubs,:enlist x; count x}];
        h:.qetl.job.stream.handler `market_data;
        {[h;x] h[`crypto_book;x]}[h] each msgs;
        r:raze {x`venue} each .qt.qetl.job.stream.md_pubs;
        .qetl.job.stream.reset `market_data;
        r};
    keep:.qpipe.job.market_data.publish;
    apart:run (a;b);
    together:run enlist a,b;
    .qpipe.job.market_data.publish:keep;
    .qunit.assertEquals[apart;`a`b;"two messages: both venues"];
    .qunit.assertEquals[together;apart;"one message: the same venues"]};

/ #1021: what a book must be is judged once, where every book enters, not
/ by each consumer: a level 0 that is not a price, and a stamp from the
/ future, are failures there and withheld under on_fail `drop.
.qt.qetl.job.stream.test_market_data_check_names_bad_levels_and_future_stamps:{[t]
    now:.z.p;
    book:{[b;bs;ts] ([] sym:enlist `EURUSD; venue:enlist `LP_A; market:enlist `fx; source_time:enlist ts;
        bid_prices:enlist b; bid_sizes:enlist bs; ask_prices:enlist enlist 1.12; ask_sizes:enlist enlist 1e6; clock:enlist `receipt)};
    rows:raze (book[enlist 1.10;enlist 1e6;now];book[enlist 0w;enlist 1e6;now];book[enlist 1.10;enlist 0f;now];
        book[`float$();`float$();now];book[enlist 1.10;enlist 1e6;now+0D00:01]);
    f:.qpipe.job.market_data.check rows;
    .qunit.assertEquals[exec row from f where check=`bad_level;1 2;"an infinite price and a zero size are not prices"];
    .qunit.assertEquals[exec row from f where check=`bad_time;enlist 4;"a book stamped a minute ahead of this host"];
    .qunit.assertEquals[3 in f`row;0b;"an empty ladder is still a withdrawal, not a failure"];
    / lead less a millisecond: timespan arithmetic only, as `%` gives a float on PeachQ
    lead:book[enlist 1.10;enlist 1e6;now+.qpipe.job.market_data.max_clock_lead-0D00:00:00.001];
    .qunit.assertEquals[count .qpipe.job.market_data.check lead;0;"a clock within market_data's lead passes"]};

/ #2564: a book superbook cannot hold - ladders of different lengths, or a
/ null source - is withheld here, or superbook throws and drops the batch.
.qt.qetl.job.stream.test_market_data_check_withholds_uneven_ladders_and_null_sources:{[t]
    now:.z.p;
    book:{[s;v;b;bs;ts] ([] sym:enlist s; venue:enlist v; market:enlist `fx; source_time:enlist ts;
        bid_prices:enlist b; bid_sizes:enlist bs; ask_prices:enlist enlist 1.12; ask_sizes:enlist enlist 1e6; clock:enlist `receipt)};
    rows:raze (book[`GBPUSD;`LP_A;1.25 1.24;1e6 2e6;now];book[`EURUSD;`LP_A;1.1 1.09;enlist 1e6;now];
        book[`EURUSD;`;enlist 1.1;enlist 1e6;now]);
    f:select from .qpipe.job.market_data.check rows where check=`malformed_book;
    .qunit.assertEquals[f`row;1 2;"uneven ladders and a null source are withheld; the good book is not"];
    .qunit.assertEquals[f`detail;("a price ladder and its size ladder differ in length";"the venue is null");"each says why"]};

/ #2883: a crypto book with no venue stamp is published on the receipt clock
/ at the plant's time, as a crypto fill is; a book with a null sym or
/ source_time is withheld as malformed.
.qt.qetl.job.stream.test_market_data_puts_an_unstamped_crypto_book_on_the_receipt_clock:{[t]
    cb:([] time:2#2026.09.17D14:32:09; source_time:(2026.09.17D10:00:01;0Np);
        venue:2#`binance_spot; sym:2#`$"BTC-USDT";
        bid_prices:2#enlist 61999 61998f; bid_sizes:2#enlist 0.5 1f;
        ask_prices:2#enlist 62001 62002f; ask_sizes:2#enlist 0.5 1f);
    md:.qpipe.job.market_data.from_crypto_book cb;
    .qunit.assertEquals[md`source_time;2026.09.17D10:00:01 2026.09.17D14:32:09;"the venue's stamp, else the plant's"];
    .qunit.assertEquals[md`clock;`venue`receipt;"each on its own clock"];
    .qunit.assertEquals[count .qpipe.job.market_data.check md;0;"and both books pass the check"]};

.qt.qetl.job.stream.test_market_data_check_withholds_a_book_with_no_sym_or_time:{[t]
    now:.z.p;
    book:{[s;ts] ([] sym:enlist s; venue:enlist `binance_spot; market:enlist `crypto; source_time:enlist ts;
        bid_prices:enlist enlist 100f; bid_sizes:enlist enlist 1f; ask_prices:enlist enlist 101f; ask_sizes:enlist enlist 1f; clock:enlist `venue)};
    rows:raze (book[`$"BTC-USDT";now];book[`;now];book[`$"BTC-USDT";0Np]);
    f:select from .qpipe.job.market_data.check rows where check=`malformed_book;
    .qunit.assertEquals[f`row;1 2;"a null sym and a null source_time are withheld; the good book is not"];
    .qunit.assertEquals[f`detail;("the sym is null";"the source_time is null");"each says why"]};

/ #2418: a quote that pulls a side (null price, zero size) is a withdrawal, an
/ empty ladder, and is published with its live side - not a one-level ladder
/ withheld as bad_level, which left the pulled side live downstream.
.qt.qetl.job.stream.test_market_data_maps_a_pulled_quote_side_to_a_withdrawal:{[t]
    t0:.z.p-0D00:00:02;
    q:([] time:(t0;t0+0D00:00:01); sym:`EURUSD`EURUSD; bid:1.1 0n; ask:1.1002 1.1003; bsize:1000000 0; asize:1000000 1000000; src:`LP_A`LP_A);
    md:.qpipe.job.market_data.from_quote q;
    .qunit.assertEquals[md`bid_prices;(enlist 1.1;`float$());"the pulled bid is an empty ladder"];
    .qunit.assertEquals[md`bid_sizes;(enlist 1e6;`float$());"and so are its sizes"];
    .qunit.assertEquals[count .qpipe.job.market_data.check md;0;"a withdrawal is not a failure"];
    `.qt.qetl.job.stream.pulled set ();
    .qetl.job.stream.checked[`market_data;.qpipe.job.market_data.check;`drop;{[t;x] `.qt.qetl.job.stream.pulled set x;};`market_data;md];
    .qunit.assertEquals[count .qt.qetl.job.stream.pulled;2;"both quotes are published, the new ask with the withdrawal"];
    bad:.qpipe.job.market_data.from_quote update bid:-1.1 from q;
    .qunit.assertEquals[exec row from .qpipe.job.market_data.check bad where check=`bad_level;enlist 0;"a negative price with a size is still not a price; the pulled one stays a withdrawal"]};

/ #3537 ETL2-2, ETL2-3: a withdrawn side as a generic empty list, integer sizes and a level priced 0 each failed the plant
/ contract or the level check, withholding the book with its valid side and the batch with the other venues' books.
.qt.qetl.job.stream.test_market_data_maps_withdrawn_zero_and_integer_ladders_to_clean_books:{[t]
    cb:([] time:3#2026.09.17D14:32:09; source_time:3#2026.09.17D10:00:01; venue:`a`b`c; sym:3#`$"BTC-USDT";
        bid_prices:(61999 61998f;();61999 0f); bid_sizes:(1 2;();1 5); ask_prices:(enlist 62001f;62001 62002f;62001 62002f); ask_sizes:(enlist 1f;0.5 1f;0.5 1f));
    md:.qpipe.job.market_data.from_crypto_book cb;
    .qunit.assertEquals[(md`bid_prices;md`bid_sizes);((61999 61998f;`float$();enlist 61999f);(1 2f;`float$();enlist 1f));"floats; the empty side typed; the zero level gone"];
    .qunit.assertEquals[count .qpipe.job.market_data.check md;0;"every book passes the check"];
    .qunit.assertEquals[count .qetl.plant.problems[`market_data;md];0;"and the plant contract"];
    fo:([] time:enlist 2026.09.17D14:32:09; sym:enlist `EURUSD; bid_prices:enlist (); bid_sizes:enlist (); ask_prices:enlist enlist 1.1; ask_sizes:enlist enlist 1000);
    md:.qpipe.job.market_data.from_fx_orderbook fo;
    .qunit.assertEquals[(md`bid_prices;md`ask_sizes);(enlist `float$();enlist enlist 1000f);"an fx depth row's withdrawn bid and integer ask size"];
    q:([] time:enlist 2026.09.17D14:32:09; sym:`EURUSD; bid:enlist 0f; ask:enlist 1.1002; bsize:enlist 1000000; asize:enlist 1000000; src:`LP_A);
    md:.qpipe.job.market_data.from_quote q;
    .qunit.assertEquals[(md`bid_prices;count .qpipe.job.market_data.check md);(enlist `float$();0);"a bid priced 0 is a withdrawal, not a bad level taking the ask with it"]};

/ X8: a level sized 0 is a level that is gone, as one priced 0 is: it must not withhold the whole book with its live levels.
.qt.qetl.job.stream.test_market_data_drops_a_zero_sized_level:{[t]
    cb:([] time:enlist 2026.09.17D14:32:09; source_time:enlist 2026.09.17D10:00:01; venue:enlist `a; sym:enlist `$"BTC-USDT";
        bid_prices:enlist 61999 61998f; bid_sizes:enlist 0 2f; ask_prices:enlist enlist 62001f; ask_sizes:enlist enlist 1f);
    md:.qpipe.job.market_data.from_crypto_book cb;
    .qunit.assertEquals[(md`bid_prices;md`bid_sizes);(enlist enlist 61998f;enlist enlist 2f);"the zero-sized top level is gone"];
    .qunit.assertEquals[count .qpipe.job.market_data.check md;0;"and the book passes the check"]};

/ #1542: a future-dated quote is withheld as bad_time and fails nothing else
/ in its batch (it once set a stale reference; #2456 removed the reference).
.qt.qetl.job.stream.test_market_data_check_stale_reference_ignores_future_rows:{[t]
    now:.z.p;
    book:{[s;v;ts] ([] sym:enlist s; venue:enlist v; market:enlist `fx; source_time:enlist ts;
        bid_prices:enlist enlist 1.1; bid_sizes:enlist enlist 1e6; ask_prices:enlist enlist 1.2; ask_sizes:enlist enlist 1e6; clock:enlist `receipt)};
    rows:raze (book[`EURUSD;`LP_A;now];book[`GBPUSD;`LP_A;now];book[`USDJPY;`LP_A;now];
        book[`EURUSD;`LP_B;now+0D00:10]);
    f:.qpipe.job.market_data.check rows;
    .qunit.assertEquals[count f;1;"only the future-dated row fails"];
    .qunit.assertEquals[exec row from f where check=`bad_time;enlist 3;"the future row is still bad_time"];
    .qunit.assertEquals[count select from f where check=`stale_quote;0;"healthy rows are not stale"];
    old:rows,book[`USDCHF;`LP_A;now-0D00:10];
    g:.qpipe.job.market_data.check old;
    .qunit.assertEquals[4 in g`row;0b;"an old row is not withheld for its age either (#2456)"]};

/ #2656: each job holds its own clock lead, read when used. Tuning superbook's
/ moves superbook and not market_data's refusal rule, and the reverse.
.qt.qetl.job.stream.test_superbook_and_market_data_hold_separate_clock_leads:{[t]
    sb:.qpipe.job.superbook.max_clock_lead;
    md:.qpipe.job.market_data.max_clock_lead;
    lib:.qf.mkt.max_clock_lead;
    .qunit.assertEquals[(sb;md);(lib;lib);"both default to the library's value"];
    `.qpipe.job.superbook.max_clock_lead set 0D00:00:01;
    `.qpipe.job.superbook.books set 0#.qpipe.job.superbook.books;
    .qetl.job.stream.wire[`superbook;{[t;x]}];
    row:([] sym:enlist `EURUSD; venue:enlist `LP_A; market:enlist `fx; source_time:enlist .z.p+0D00:00:00.600;
        bid_prices:enlist enlist 1.10; bid_sizes:enlist enlist 1e6; ask_prices:enlist enlist 1.12; ask_sizes:enlist enlist 1e6; clock:enlist `receipt);
    r:@[{.qpipe.job.superbook.on_batch[`market_data;x]; count .qpipe.job.superbook.books};row;{x}];
    refused:count .qpipe.job.market_data.check row;
    `.qpipe.job.superbook.max_clock_lead set sb;
    `.qpipe.job.superbook.books set 0#.qpipe.job.superbook.books;
    .qunit.assertEquals[r;1;"a row 600ms ahead counts once superbook's lead is a second"];
    .qunit.assertEquals[refused;1;"while market_data still refuses it at its own, unchanged lead"];
    .qunit.assertEquals[.qf.mkt.max_clock_lead;lib;"and the library constant was never the setting"]};

.qt.qetl.job.stream.test_superbook_audits_its_own_clock_lead:{[t]
    .qunit.assertTrue[`.qpipe.job.superbook.max_clock_lead in .qetl.cfg.audit.watching `superbook;"superbook audits the lead it uses"];
    .qunit.assertEquals[`.qf.mkt.max_clock_lead in .qetl.cfg.audit.watching `superbook;0b;"not the library constant"]};

/ --- fx_positions loads its limits at start (#1112) -------------------------
/ Nothing used to: only tests called load_limits, so a running fxpositions1
/ policed nothing and alert_sink, fed by fx_limit_breach, never fired.

/ A limits CSV under build/, with `rows` under the header.
.qt.qetl.job.stream.limits_file:{[rows]
    system "mkdir -p build";
    f:":build/sjtest_fx_limits.csv";
    (hsym `$f) 0: enlist["sym,book,product,metric,cap,severity"],rows;
    1_f}

/ fx_positions started on the fake transport, with no limits held, and
/ whether its transport was connected.
.qt.qetl.job.stream.start_fx:{[path]
    .qt.qetl.job.stream.reset[];
    `.qpipe.job.fx_positions.limits set 0#.qpipe.job.fx_positions.limits;
    setenv[`UQF_FX_POSITION_LIMITS;path];
    `.qt.qetl.job.stream.connected set 0b;
    tr:@[.qt.qetl.job.stream.fake_transport[`fx_positions;()];`connect;:;{[] `.qt.qetl.job.stream.connected set 1b;}];
    @[.qetl.job.stream.start[`fx_positions];tr;{x}]}

.qt.qetl.job.stream.test_fx_positions_loads_its_limits_file_at_start:{[t]
    r:.qt.qetl.job.stream.start_fx[.qt.qetl.job.stream.limits_file[("EURUSD,london,spot,base_qty,1000000,hard";"GBPUSD,london,spot,base_qty,2000000,soft")]];
    .qunit.assertEquals[(r;.qt.qetl.job.stream.connected);(`fx_positions;1b);"started"];
    .qunit.assertEquals[exec cap from .qpipe.job.fx_positions.limits;1e6 2e6;"both limits are policed from the first tick"]};

.qt.qetl.job.stream.test_a_malformed_limits_file_stops_the_start_before_it_connects:{[t]
    r:.qt.qetl.job.stream.start_fx[.qt.qetl.job.stream.limits_file[enlist "EURUSD,,spot,base_qty,1000000,hard"]];
    .qunit.assertTrue[(10h=type r) and r like "load_limits: book is null on some limit*";"refused, as load_limits refuses it"];
    .qunit.assertEquals[.qt.qetl.job.stream.connected;0b;"and nothing was opened: the job does not run blind"]};

.qt.qetl.job.stream.test_a_missing_limits_file_is_named:{[t]
    r:.qt.qetl.job.stream.start_fx["build/no_such_limits.csv"];
    .qunit.assertTrue[r like "read_limits: build/no_such_limits.csv does not exist*";"the path is in the refusal"]};

/ KDB-X renamed the repeated column to sym1 and PeachQ kept both: the file is refused by name on both.
.qt.qetl.job.stream.test_a_limits_file_repeating_a_column_is_refused:{[t]
    system "mkdir -p build";
    (hsym `$"build/sjtest_fx_dup.csv") 0: ("sym,sym,book,product,metric,cap,severity";"EURUSD,EURUSD,london,spot,base_qty,1000000,hard");
    .qunit.assertThrows[.qpipe.job.fx_positions.read_limits;"build/sjtest_fx_dup.csv";"read_limits: build/sjtest_fx_dup.csv repeats the column sym";"a repeated header"]};

.qt.qetl.job.stream.test_no_limits_file_starts_and_polices_nothing:{[t]
    .qunit.assertEquals[(.qt.qetl.job.stream.start_fx[""];count .qpipe.job.fx_positions.limits);(`fx_positions;0);
        "it still starts - limits can be loaded over IPC - and says so in a warning"]};

.qt.qetl.job.stream.test_fx_positions_limits_are_watched:{[t]
    .qunit.assertTrue[`.qpipe.job.fx_positions.limits in .qetl.cfg.audit.watching `fx_positions;
        "a change over IPC, or a restart that drops one, reaches config_change"]};

.qt.qetl.job.stream.test_on_start_must_be_callable:{[t]
    base:`procname`subscribe_to`outputs`period`on_timer!(`sjonstart1;`symbol$();`symbol$();0D00:00:01;{[] });
    .qunit.assertThrows[.qetl.job.stream.define[`sj_on_start_bad;];base,enlist[`on_start]!enlist 1;
        "*on_start must be a niladic function*";"refused at declaration"]};

/ --- the plant's contract at the seam (#1074) -----------------------------
/ Every job's publish holds a batch for a plant table to that table's
/ contract, the one a polling feed's page already passes - so a batch the
/ tickerplant would store wrong, positionally, is withheld instead.

/ One fx_orderbook row, as fx_orderbook_feed's columns list it.
.qt.qetl.job.stream.ob:{[] (enlist `EURUSD;enlist 1.1 1.0;enlist 1 2f;enlist 1.2 1.3;enlist 1 2f)}

/ fx_orderbook_feed's own publish, wired to the recorder.
.qt.qetl.job.stream.ob_publish:{[t;x] .qt.qetl.job.stream.reset[]; .qpipe.job.fx_orderbook_feed.publish[t;x]}

.qt.qetl.job.stream.test_a_batch_that_fits_its_plant_table_publishes:{[t]
    .qt.qetl.job.stream.ob_publish[`fx_orderbook;.qt.qetl.job.stream.ob[]];
    .qunit.assertEquals[count .qt.qetl.job.stream.published;1;"a well-formed column list goes out"]};

.qt.qetl.job.stream.test_a_nested_column_of_the_wrong_type_is_withheld:{[t]
    before:.qetl.stream_health.of[`fx_orderbook_feed]`failed;
    / sizes as longs: what fx_orderbook_feed published before this check
    .qt.qetl.job.stream.ob_publish[`fx_orderbook;@[.qt.qetl.job.stream.ob[];2;:;enlist 1 2]];
    h:.qetl.stream_health.of`fx_orderbook_feed;
    .qunit.assertEquals[(count .qt.qetl.job.stream.published;h[`failed]-before);0 1;"nothing sent, and the job reads failing"];
    .qunit.assertTrue[(h`last_error) like "plant contract: fx_orderbook.bid_sizes row 0 holds a value of type 7h*";
        "naming the table, column and row"]};

.qt.qetl.job.stream.test_the_withheld_log_line_says_why_and_which_gate:{[t]
    / #2954: a contract refusal logged "publish check withheld rows" with failures="" and nothing else
    bad:@[.qt.qetl.job.stream.ob[];2;:;enlist 1 2];
    lines:.qt.qetl.job.stream.logged[`fx_orderbook_feed;{[bad;x] .qt.qetl.job.stream.ob_publish[`fx_orderbook;bad]}[bad]];
    ln:first lines where "plant contract withheld rows"~/:lines[;1];
    .qunit.assertTrue[(last ln)[`reason] like "plant contract: fx_orderbook.bid_sizes row 0 holds a value of type 7h*";
        "the refusal reason is in the log line, no longer only in stream health"];
    .qunit.assertFalse[any "publish check withheld rows"~/:lines[;1];"and a contract refusal does not claim a check ran"]};

/ #3261: a table outside the job's outputs was logged as a plant-contract refusal, though no contract was read.
.qt.qetl.job.stream.test_an_undeclared_table_is_logged_as_undeclared:{[t]
    lines:.qt.qetl.job.stream.logged[`fx_orderbook_feed;{[x] .qt.qetl.job.stream.ob_publish[`sj_typo_table;([] a:1 2)]}];
    ln:first lines where "undeclared table withheld rows"~/:lines[;1];
    .qunit.assertTrue[(last ln)[`reason] like "sj_typo_table is not in the job's outputs*";"named for the gate that withheld it"];
    .qunit.assertFalse[any "plant contract withheld rows"~/:lines[;1];"and it does not claim a contract was read"]};

.qt.qetl.job.stream.test_a_failing_check_is_logged_as_a_check_with_its_reason:{[t]
    pub:.qt.qetl.job.stream.check_probe[`sj_check_why;`sjcheckwhy1;`hold;.qt.qetl.job.stream.neg_check];
    lines:.qt.qetl.job.stream.logged[`sj_check_why;{[pub;x] (get pub)[`probe_out;([] v:1 -2 3)]}[pub]];
    ln:first lines where "publish check withheld rows"~/:lines[;1];
    .qunit.assertEquals[(last ln)`reason;"check failed: 1 failure(s)";"the reason a check withheld the batch"]};

.qt.qetl.job.stream.test_columns_out_of_the_plant_order_are_withheld:{[t]
    book_rows:flip `sym`bid_prices`bid_sizes`ask_prices`ask_sizes!.qt.qetl.job.stream.ob[];
    .qt.qetl.job.stream.ob_publish[`fx_orderbook;`sym`ask_prices`ask_sizes`bid_prices`bid_sizes xcols book_rows];
    .qunit.assertEquals[count .qt.qetl.job.stream.published;0;"a tickerplant would have stored the asks as bids"];
    .qunit.assertTrue[((.qetl.stream_health.of`fx_orderbook_feed)`last_error) like "*fx_orderbook has columns sym ask_prices*";
        "and the columns are named"]};

/ Every publisher drops a `time` the job sent - the plant stamps its own - so
/ the contract must not refuse one either (a bundle's feed sends it).
.qt.qetl.job.stream.test_a_batch_carrying_its_own_time_still_publishes:{[t]
    book_rows:flip `sym`bid_prices`bid_sizes`ask_prices`ask_sizes!.qt.qetl.job.stream.ob[];
    .qt.qetl.job.stream.ob_publish[`fx_orderbook;`time xcols update time:.z.p from book_rows];
    .qunit.assertEquals[count .qt.qetl.job.stream.published;1;"the time is the publisher's to drop, not a reason to withhold"]};

.qt.qetl.job.stream.test_a_column_list_of_the_wrong_length_is_withheld:{[t]
    .qt.qetl.job.stream.ob_publish[`fx_orderbook;-1_.qt.qetl.job.stream.ob[]];
    .qunit.assertEquals[count .qt.qetl.job.stream.published;0;"four vectors cannot be five columns"];
    .qt.qetl.job.stream.ob_publish[`fx_orderbook;@[.qt.qetl.job.stream.ob[];0;:;`EURUSD`GBPUSD]];
    .qunit.assertEquals[count .qt.qetl.job.stream.published;0;"nor can columns of different lengths be rows"]};

/ #3153: a table outside outputs that the plant does not carry - a typo of the
/ output's name, say - passed unchecked, and a TorQ plant drops a table it does
/ not carry without a word. It is withheld by name, counted as failed.
.qt.qetl.job.stream.test_a_table_outside_outputs_the_plant_does_not_carry_is_withheld_by_name:{[t]
    before:.qetl.stream_health.of[`fx_orderbook_feed]`failed;
    .qt.qetl.job.stream.ob_publish[`sjtest_local;([] anything:1 2)];
    h:.qetl.stream_health.of`fx_orderbook_feed;
    .qunit.assertEquals[count .qt.qetl.job.stream.published;0;"nothing reaches the plant"];
    .qunit.assertEquals[h`failed;before+1;"the batch is counted as failed"];
    .qunit.assertTrue[(h`last_error) like "*sjtest_local is not in the job's outputs*";"naming the table and the fix"]};

/ A table the plant does not carry that the job declares in outputs is its own business.
.qt.qetl.job.stream.test_a_declared_table_the_plant_does_not_carry_passes_unchecked:{[t]
    n:.qetl.job.stream.contracted[`sj_local;enlist `sjtest_local;.qetl.plant.names[];{[t;x] count x};`sjtest_local;([] anything:1 2)];
    .qunit.assertEquals[n;2;"handed to the publisher as it is"]};

/ #2897: a plant table the job did not list in outputs skipped the contract,
/ so a quote with bid and ask swapped reached the plant, stored positionally.
/ It is withheld, named, and counted - the contract, check_publishable and the
/ job graph all read outputs, so an undeclared plant table is a declaration bug.
.qt.qetl.job.stream.test_a_plant_table_missing_from_outputs_is_withheld_by_name:{[t]
    q1:([] sym:enlist `EURUSD; bid:enlist 1.1; ask:enlist 1.2; bsize:enlist 1; asize:enlist 2; mode:enlist " "; ex:enlist "N"; src:enlist `x);
    q1:(cols[.qetl.plant.published `quote] inter cols q1)#q1;
    before:.qetl.stream_health.of[`fx_orderbook_feed]`failed;
    .qt.qetl.job.stream.ob_publish[`quote;`sym`ask`bid xcols q1];
    h:.qetl.stream_health.of`fx_orderbook_feed;
    .qunit.assertEquals[count .qt.qetl.job.stream.published;0;"nothing reaches the plant"];
    .qunit.assertEquals[h`failed;before+1;"the batch is counted as failed"];
    .qunit.assertTrue[(h`last_error) like "*quote is a plant table the job does not declare in outputs*";"naming the table and the fix"]};

/ #1073: state says how it survives a restart - rebuilt by replay, or
/ declared ephemeral with the reason - or the job is refused where it is
/ declared.
.qt.qetl.job.stream.recovering:{[extra]
    `.qpipe.job.sj_rec.book set ([] sym:`symbol$(); qty:`float$());
    / the dict in parentheses: right to left, `,extra` would join the values
    (`procname`subscribe_to`outputs`on_batch`state!(`sjrec1;enlist `quote;`symbol$();{[t;x]};enlist `book)),extra}

.qt.qetl.job.stream.test_state_without_a_recovery_policy_is_refused:{[t]
    .qunit.assertThrows[.qetl.job.stream.define[`sj_rec;];.qt.qetl.job.stream.recovering[()!()];
        "*declares state but not how it recovers*";"neither replay nor ephemeral"];
    .qunit.assertThrows[.qetl.job.stream.define[`sj_rec;];.qt.qetl.job.stream.recovering[`replay`ephemeral!(1b;"why")];
        "*declares replay 1b and ephemeral*";"both is a contradiction"];
    .qunit.assertThrows[.qetl.job.stream.define[`sj_rec;];.qt.qetl.job.stream.recovering[enlist[`ephemeral]!enlist `why];
        "*ephemeral must be a string*";"a reason, in words"]};

.qt.qetl.job.stream.test_ephemeral_is_checked_without_state_too:{[t]
    d:{(enlist `state) _ .qt.qetl.job.stream.recovering x};
    .qunit.assertThrows[.qetl.job.stream.define[`sj_rec;];d enlist[`ephemeral]!enlist `why;
        "*ephemeral must be a string*";"a symbol reason, no state"];
    .qunit.assertThrows[.qetl.job.stream.define[`sj_rec;];d `replay`ephemeral!(1b;"why");
        "*declares replay 1b and ephemeral*";"both, no state"]};

.qt.qetl.job.stream.test_state_with_a_recovery_policy_is_accepted:{[t]
    .qunit.assertEquals[.qetl.job.stream.define[`sj_rec;.qt.qetl.job.stream.recovering[enlist[`ephemeral]!enlist "a test fixture"]];`sj_rec;"ephemeral, with its reason"];
    `.qetl.job.stream.jobs set (enlist `sj_rec) _ .qetl.job.stream.jobs;
    `.qetl.job.stream.initial set (enlist `sj_rec) _ .qetl.job.stream.initial;
    `.qetl.job.stream.procnames set (enlist `sjrec1) _ .qetl.job.stream.procnames}

/ --- the options every job kind passes through to define (#1232) --------------

/ A valid value for each passthrough key. check and on_fail only validate
/ together, so each is declared with its partner.
.qt.qetl.job.stream.passthrough_values:`start_with_all`note`on_start`check`on_fail`q!(1b;"a note";{[] };.qt.qetl.job.stream.neg_check;`hold;"kdbx>=4.1 peachq")

/ The declaration extras that exercise key k.
.qt.qetl.job.stream.passthrough_extra:{[k] $[k in `check`on_fail; `check`on_fail#.qt.qetl.job.stream.passthrough_values; enlist[k]#.qt.qetl.job.stream.passthrough_values]}

/ Declare one instance of a kind with the extras. Each kind gets the smallest
/ valid declaration its own suite uses, under a name and procname of its own.
.qt.qetl.job.stream.kind_declare:{[kind;nm;extra]
    pn:`$string[nm],"1";
    if[kind=`bars;
        :.qetl.job.stream.at_bars[nm;@[.qt.qetl.job.stream.bars.decl[];`procname;:;pn],extra]];
    if[kind=`horizon;
        .qt.qetl.job.stream.horizons.define_transform[];
        :.qetl.job.stream.at_horizons[nm;@[.qt.qetl.job.stream.horizons.decl[];`procname;:;pn],extra]];
    if[kind=`rolling;
        .qt.qetl.job.stream.rolling.define_transform[];
        :.qetl.job.stream.at_rolling[nm;@[.qt.qetl.job.stream.rolling.decl[];`procname;:;pn],extra]];
    if[kind=`normalizer;
        .qt.qetl.job.stream.normalizer.mk_xf[`normtest_good;.qt.qetl.job.stream.normalizer.canon;.qt.qetl.job.stream.normalizer.good];
        (` sv `.qpipe.job,nm,`publish) set .qetl.job.stream.unwired nm;
        :.qetl.job.stream.normalize[nm;(`procname`output`input!(pn;.qt.qetl.job.stream.normalizer.canon;(enlist `src)!enlist `normtest_good)),extra]];
    '"kind_declare: no builder for kind ",string kind}

.qt.qetl.job.stream.passthrough_kinds:`bars`horizon`rolling`normalizer

/ Forget a job kind_declare registered, so later suites (the job-output
/ contracts drive every registered publishing job) do not inherit it.
.qt.qetl.job.stream.forget_kind_job:{[kind;nm]
    reg:` sv `.qetl.job.stream,$[kind=`horizon;`horizons;kind],`registry;
    reg set (enlist nm) _ get reg;
    `.qetl.job.stream.procnames set (key[.qetl.job.stream.procnames] where nm=value .qetl.job.stream.procnames) _ .qetl.job.stream.procnames;
    `.qetl.job.stream.jobs set (enlist nm) _ .qetl.job.stream.jobs;
    `.qetl.job.stream.initial set (enlist nm) _ .qetl.job.stream.initial}

.qt.qetl.job.stream.test_every_passthrough_key_has_a_test_value:{[t]
    .qunit.assertEquals[asc key .qt.qetl.job.stream.passthrough_values;asc .qetl.job.stream.passthrough_keys;
        "a new passthrough key fails here until a valid value is written for it"]};

.qt.qetl.job.stream.test_every_kind_accepts_and_forwards_every_passthrough_key:{[t]
    cases:.qt.qetl.job.stream.passthrough_kinds cross .qetl.job.stream.passthrough_keys;
    {[c]
        kind:c 0; k:c 1;
        nm:`$"sj_pt_",string[kind],"_",string k;
        extra:.qt.qetl.job.stream.passthrough_extra[k];
        .qt.qetl.job.stream.kind_declare[kind;nm;extra];
        d:.qetl.job.stream.def nm;
        .qunit.assertTrue[all (key extra) in key d;string[kind]," forwards ",string[k]];
        .qunit.assertEquals[d each key extra;value extra;string[kind]," forwards ",string[k]," unchanged"];
        .qt.qetl.job.stream.forget_kind_job[kind;nm]} each cases};

.qt.qetl.job.stream.test_a_forwarded_key_is_validated_once_by_define_for_every_kind:{[t]
    {[kind]
        nm:`$"sj_ptbad_",string kind;
        .qunit.assertThrows[.qt.qetl.job.stream.kind_declare[kind;nm;];enlist[`on_fail]!enlist `drop;
            "*on_fail without a check*";string[kind]," is refused by define, not by its own copy"];
        .qunit.assertThrows[.qt.qetl.job.stream.kind_declare[kind;nm;];enlist[`note]!enlist 5;
            "*note must be a string*";string[kind]," note"];
        .qunit.assertThrows[.qt.qetl.job.stream.kind_declare[kind;nm;];enlist[`q]!enlist "kdbx>=4.x";
            "*q holds kdbx>=4.x, which is not kdbx*";string[kind]," q (#2747)"]} each .qt.qetl.job.stream.passthrough_kinds};

/ #3088 item 22: the unknown-key check was behind the name check, so a typo'd key on a held name read as a name clash.
.qt.qetl.job.stream.test_an_unknown_key_is_refused_before_the_name_is_looked_at:{[t]
    d:`procname`subscribe_to`outputs`on_batch!(`sj_unk1;`sj_unk_src;enlist `sj_unk_out;{[t;x] x});
    .qetl.job.stream.define[`sj_unk;d];
    .qunit.assertThrows[.qetl.job.stream.define[`sj_unk;];d,enlist[`start_with_al]!enlist 1b;
        "define: sj_unk declares start_with_al, which a streaming job does not take*";"a typo on a held name names the typo"];
    / forgotten, so the job-output contracts (which drive every registered publishing job) do not inherit it
    `.qetl.job.stream.procnames set (key[.qetl.job.stream.procnames] where `sj_unk=value .qetl.job.stream.procnames) _ .qetl.job.stream.procnames;
    `.qetl.job.stream.jobs set (enlist `sj_unk) _ .qetl.job.stream.jobs;
    `.qetl.job.stream.initial set (enlist `sj_unk) _ .qetl.job.stream.initial};

/ #3153 ARCH-4: every error the cross pricer threw became a pair left out - no
/ error, no log - so a structural defect read as a pair whose legs are unquoted.
/ Only "no chain yet" and "no quote yet" leave a pair out; anything else is raised.
.qt.qetl.job.stream.test_cross_reprice_raises_a_pricer_error_that_is_not_an_unpriced_pair:{[t]
    q:.qt.qetl.job.stream.quote_row;
    d:.qt.qetl.job.stream.d;
    book:(q[d 0;`GBPUSD;1.3;1.3002]),q[d 0;`USDJPY;150f;150.02];
    .qunit.assertEquals[count .qpipe.job.cross.reprice_crosses[book;d 2];1;"the quoted cross is priced, the others left out"];
    saved:.qf.mkt.cross_book_at;
    .qf.mkt.cross_book_at:{[a;b;c;d;e] '"price_leg_books: a defect"};
    r:@[{(1b;.qpipe.job.cross.reprice_crosses[x;y])}[book];d 2;{(0b;x)}];
    .qf.mkt.cross_book_at:saved;
    .qunit.assertEquals[r;(0b;"price_leg_books: a defect");"raised for on_batch to count and log, not read as no price"]};

/ Legs too thin to fill size_unit price no cross at size_unit: the unfilled side is null, and so the mid; neither filled, no row (hunt 1220 streaming2 #1).
.qt.qetl.job.stream.test_cross_reprice_leaves_a_side_its_legs_cannot_fill_unpriced:{[t]
    d:.qt.qetl.job.stream.d;
    ob:{[t;s;bp;bs;ap;as] ([] time:enlist t; sym:enlist s; bid_prices:enlist "f"$bp; bid_sizes:enlist "f"$bs; ask_prices:enlist "f"$ap; ask_sizes:enlist "f"$as)};
    jpy:ob[d 0;`USDJPY;enlist 150f;enlist 5e6;enlist 150.02;enlist 5e6];
    thin:`sym`time xasc ob[d 0;`GBPUSD;1.3 1.2;1 1f;1.3002 1.4;1 1f],jpy;
    .qunit.assertEquals[count .qpipe.job.cross.reprice_crosses[thin;d 2];0;"two pounds on each side price no 1e6 cross"];
    half:`sym`time xasc ob[d 0;`GBPUSD;enlist 1.3;enlist 5e6;enlist 1.3002;enlist 1f],jpy;
    r:first .qpipe.job.cross.reprice_crosses[half;d 2];
    .qunit.assertEquals[(r`sym;null r`bid;null r`ask;null r`mid);(`GBPJPY;0b;1b;1b);"the deep bid is priced, the thin ask and the mid are not"]};

/ #3153 STREAM-9: under on_fail `drop the rows a check named were dropped and the
/ rest published only for an unkeyed table; a keyed table, a dict of columns or a
/ list of columns - shapes the seam takes - was withheld whole.
.qt.qetl.job.stream.test_a_drop_check_publishes_the_clean_rows_of_every_batch_shape:{[t]
    .qt.support.save_stream_jobs[`.qt.qetl.job.stream];
    .qetl.job.stream.define[`sj_shapes;`procname`subscribe_to`outputs`on_batch`check`on_fail!(`sj_shapes1;`symbol$();enlist `sj_shapes_out;{[t;x]};
        {[x] r:0!$[.Q.qt x; x; 99h=type x; flip x; flip `k`v!x];
            ([] check:enlist `neg; status:enlist `fail; detail:enlist "v<0"; row:enlist first where 0>r`v)};`drop)];
    .qt.qetl.job.stream.shapes_sent:();
    .qetl.job.stream.wire[`sj_shapes;{[t;x] .qt.qetl.job.stream.shapes_sent,:enlist x; count x}];
    b:([] k:`a`b`c; v:-1 2 3);
    {[b] .qpipe.job.sj_shapes.publish[`sj_shapes_out;b]} each (b;1!b;flip b;value flip b);
    s:.qt.qetl.job.stream.shapes_sent;
    .qt.support.restore_stream_jobs[`.qt.qetl.job.stream];
    .qunit.assertEquals[count s;4;"every shape publishes its clean rows"];
    .qunit.assertEquals[s;(1_b;1!1_b;flip 1_b;value flip 1_b);"each in its own shape, the bad row out"]};
