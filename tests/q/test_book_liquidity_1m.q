/ test_book_liquidity_1m.q - the registered one-minute liquidity job and its backfill twin (#1397).
/ .
/ Drives the REAL job, book_liquidity_1m1 (.qpipe.job.book_liquidity_1m), through its
/ bars-kind handlers with a moved clock and a recorder for publish, so the shell and
/ the shipped calculation are tested together - and proves the job path calls the
/ extracted transforms (tests/q/test_book_liquidity.q has those on their own). Its
/ backfill twin is hdb_book_liquidity_1m_backfill.


.qt.qpipe.job.book_liquidity_1m.t0:2026.10.09D10:00:00

/ The clock the job reads, which the tests move.
.qt.qpipe.job.book_liquidity_1m.clock:.qt.qpipe.job.book_liquidity_1m.t0

.qt.qpipe.job.book_liquidity_1m.sent:()

/ One market_data row, as the plant delivers it (time is the receipt stamp).
/ @param st the book's source_time
/ @param src provider
/ @param mkt market
/ @param bp bid prices
/ @param bs bid sizes
/ @param ap ask prices
/ @param ak ask sizes
.qt.qpipe.job.book_liquidity_1m.upd:{[st;src;mkt;bp;bs;ap;ak]
    ([] time:enlist st+0D00:00:00.040; sym:enlist `EURUSD; venue:enlist src; market:enlist mkt;
        source_time:enlist st; bid_prices:enlist bp; bid_sizes:enlist bs; ask_prices:enlist ap; ask_sizes:enlist ak)}

/ UQFDEPTH's reference book: 1m at 1.1000 then 2m at 1.0999 on the bid, 1m at 1.1001
/ then 2m at 1.1003 on the ask.
.qt.qpipe.job.book_liquidity_1m.lp_a:{[st] .qt.qpipe.job.book_liquidity_1m.upd[st;`UQFDEPTH;`fx;1.1000 1.0999;1e6 2e6;1.1001 1.1003;1e6 2e6]}

.qt.qpipe.job.book_liquidity_1m.fresh:{[]
    .qetl.job.stream.reset `book_liquidity_1m;
    `.qt.qpipe.job.book_liquidity_1m.clock set .qt.qpipe.job.book_liquidity_1m.t0;
    `.qt.qpipe.job.book_liquidity_1m.sent set ();
    .qt.qpipe.job.book_liquidity_1m.stand_in_clock[];
    .qetl.job.stream.wire[`book_liquidity_1m;{[t;x] .qt.qpipe.job.book_liquidity_1m.sent,:enlist (t;x); count x}];}

.qt.qpipe.job.book_liquidity_1m.feed:{[rows] .qpipe.job.book_liquidity_1m.on_batch[`market_data;rows]}
.qt.qpipe.job.book_liquidity_1m.published:{[] raze last each .qt.qpipe.job.book_liquidity_1m.sent}

.qt.qpipe.job.book_liquidity_1m.saved:()

.qt.qpipe.job.book_liquidity_1m.stand_in_clock:{[]
    if[not 100h=type .qt.qpipe.job.book_liquidity_1m.saved; `.qt.qpipe.job.book_liquidity_1m.saved set .qpipe.job.book_liquidity_1m.now];
    .qpipe.job.book_liquidity_1m.now:{[] .qt.qpipe.job.book_liquidity_1m.clock}}

.qt.qpipe.job.book_liquidity_1m.restore_clock:{[] if[100h=type .qt.qpipe.job.book_liquidity_1m.saved; .qpipe.job.book_liquidity_1m.now:.qt.qpipe.job.book_liquidity_1m.saved]}

.qt.qpipe.job.book_liquidity_1m.tearDown_clock:{[]
    `.qpipe.transform.book_liquidity_1m.sizes`.qpipe.transform.book_liquidity_1m.used set' (1e6 5e6 10e6;2#enlist 1e6 5e6 10e6);
    .qt.qpipe.job.book_liquidity_1m.restore_clock[]; .qetl.job.stream.reset `book_liquidity_1m}

/ What jobout drives it with: one FX book, then the day's end, which closes its window.
.qt.qpipe.job.book_liquidity_1m.contract_driver:{[]
    .qetl.job.stream.reset `book_liquidity_1m;
    `.qt.qpipe.job.book_liquidity_1m.clock set .qt.qpipe.job.book_liquidity_1m.t0;
    .qt.qpipe.job.book_liquidity_1m.stand_in_clock[];
    .qt.qpipe.job.book_liquidity_1m.feed[.qt.qpipe.job.book_liquidity_1m.lp_a[.qt.qpipe.job.book_liquidity_1m.t0+0D00:00:10]];
    .qpipe.job.book_liquidity_1m.on_endofday 2026.10.09;
    .qt.qpipe.job.book_liquidity_1m.restore_clock[];
    }

.qt.qpipe.job.book_liquidity_1m.test_a_bars_job_reads_the_process_clock_by_default:{[t]
    before:.z.p;
    at:.qpipe.job.book_liquidity_1m.now[];
    .qunit.assertTrue[at within (before;.z.p);"the kind's default clock is .z.p - .u.upd stamps rows in it"]};

.qt.qpipe.job.book_liquidity_1m.test_the_declaration_is_the_one_minute_source_time_job:{[t]
    d:.qetl.job.stream.bars.def `book_liquidity_1m;
    .qunit.assertEquals[(d`width;d`event_time;d`by;d`input);(0D00:01:00;`source_time;`sym`venue;`books);
        "one-minute windows on the book's own clock, per provider"];
    .qunit.assertEquals[.qetl.job.stream.def[`book_liquidity_1m]`subscribe_to;enlist `market_data;"reads market_data"];
    .qunit.assertEquals[.qetl.job.stream.def[`book_liquidity_1m]`outputs;enlist `book_liquidity_1m;"publishes book_liquidity_1m"];
    .qunit.assertEquals[.qetl.job.stream.def[`book_liquidity_1m]`start_with_all;0b;"on demand, not in start-all"]};

.qt.qpipe.job.book_liquidity_1m.test_the_job_is_the_twins_stream_job_and_shares_its_key_and_calculation:{[t]
    .qunit.assertEquals[.qetl.uptime.twins `book_liquidity_1m;enlist `hdb_book_liquidity_1m_backfill;"the backfill refills it"];
    w:.qetl.job.bounded.def `hdb_book_liquidity_1m_backfill;
    .qunit.assertEquals[(w`dataset;w`window_column;w`align);(`book_liquidity_1m;`bar_start;0D00:01:00);"same table, same window, same width"];
    .qunit.assertEquals[w`target_key;`sym`venue`settlement`category`req_size`bar_start;"one key"]};

.qt.qpipe.job.book_liquidity_1m.test_a_known_book_publishes_its_hand_worked_minute:{[t]
    .qt.qpipe.job.book_liquidity_1m.fresh[];
    .qt.qpipe.job.book_liquidity_1m.feed[.qt.qpipe.job.book_liquidity_1m.lp_a[.qt.qpipe.job.book_liquidity_1m.t0+0D00:00:10]];
    .qpipe.job.book_liquidity_1m.close_ready .qt.qpipe.job.book_liquidity_1m.t0+0D00:01:05;
    b:`req_size xasc .qt.qpipe.job.book_liquidity_1m.published[];
    .qunit.assertEquals[count b;3;"one row per requested size"];
    .qunit.assertEquals[b`req_size;1e6 5e6 10e6;"the declared sizes"];
    .qunit.assertEquals[(b`bar_start;b`snapshots);(3#.qt.qpipe.job.book_liquidity_1m.t0;3#1);"one snapshot in the minute of its source_time"];
    .qunit.assertEquals[(b`settlement;b`category);(3#`unspecified;3#`unspecified);"market_data cannot say"];
    / 1m: the best level. 5m: the book holds 3m, so it is partial. 10m: likewise
    .qt.support.assertApprox[b`bid_price;1.1000,2#(1.1000+(2*1.0999))%3;1e-9;"bid prices: the best level, then the blend of everything the book holds"];
    .qunit.assertEquals[b`bid_qty;1e6 3e6 3e6;"quantity actually available"];
    .qunit.assertEquals[b`bid_full_ratio;1 0 0f;"only the 1m request is filled in full"];
    .qunit.assertEquals[b`ask_full_ratio;1 0 0f;"and on the ask side"]};

/ Record a call by name, then run the original.
.qt.qpipe.job.book_liquidity_1m.spy1:{[orig;n;a] `.qt.qpipe.job.book_liquidity_1m.hits set .qt.qpipe.job.book_liquidity_1m.hits,n; orig a}
.qt.qpipe.job.book_liquidity_1m.spy2:{[orig;n;a;b] `.qt.qpipe.job.book_liquidity_1m.hits set .qt.qpipe.job.book_liquidity_1m.hits,n; orig[a;b]}

.qt.qpipe.job.book_liquidity_1m.test_the_job_path_invokes_the_extracted_transforms:{[t]
    .qt.qpipe.job.book_liquidity_1m.fresh[];
    `.qt.qpipe.job.book_liquidity_1m.hits set `symbol$();
    o1:.qpipe.transform.book_liquidity.from_market_data;
    o2:.qpipe.transform.book_liquidity.snapshot;
    o3:.qpipe.transform.book_liquidity.minute;
    .qpipe.transform.book_liquidity.from_market_data:.qt.qpipe.job.book_liquidity_1m.spy1[o1;`from_market_data;];
    .qpipe.transform.book_liquidity.snapshot:.qt.qpipe.job.book_liquidity_1m.spy2[o2;`snapshot;;];
    .qpipe.transform.book_liquidity.minute:.qt.qpipe.job.book_liquidity_1m.spy1[o3;`minute;];
    r:@[{.qt.qpipe.job.book_liquidity_1m.feed[.qt.qpipe.job.book_liquidity_1m.lp_a[.qt.qpipe.job.book_liquidity_1m.t0+0D00:00:10]]; .qpipe.job.book_liquidity_1m.close_ready .qt.qpipe.job.book_liquidity_1m.t0+0D00:01:05; 1b};::;{[e] e}];
    .qpipe.transform.book_liquidity.from_market_data:o1;
    .qpipe.transform.book_liquidity.snapshot:o2;
    .qpipe.transform.book_liquidity.minute:o3;
    .qunit.assertEquals[r;1b;"the job ran"];
    .qunit.assertEquals[.qt.qpipe.job.book_liquidity_1m.hits;`from_market_data`snapshot`minute;"the registered job's batch went through the market_data adapter, the snapshot and the minute average, in that order"];
    .qunit.assertTrue[0<count .qt.qpipe.job.book_liquidity_1m.published[];"and published what they returned"]};

.qt.qpipe.job.book_liquidity_1m.test_a_crypto_book_and_a_malformed_book_leave_no_row:{[t]
    .qt.qpipe.job.book_liquidity_1m.fresh[];
    .qt.qpipe.job.book_liquidity_1m.feed[.qt.qpipe.job.book_liquidity_1m.upd[.qt.qpipe.job.book_liquidity_1m.t0+0D00:00:10;`binance;`crypto;enlist 61999f;enlist 1f;enlist 62001f;enlist 1f]];
    .qt.qpipe.job.book_liquidity_1m.feed[.qt.qpipe.job.book_liquidity_1m.upd[.qt.qpipe.job.book_liquidity_1m.t0+0D00:00:20;`UQFFX;`fx;1.1 1.09;enlist 1e6;enlist 1.2;enlist 1e6]];
    .qpipe.job.book_liquidity_1m.close_ready .qt.qpipe.job.book_liquidity_1m.t0+0D00:01:05;
    .qunit.assertEquals[count .qt.qpipe.job.book_liquidity_1m.published[];0;"neither is an eligible FX book"]};

/ A book from a source with no declared ladder kind is set aside, not refused for the
/ whole batch: before #3199 its refusal held every provider's minute open forever.
.qt.qpipe.job.book_liquidity_1m.test_an_undeclared_source_does_not_stall_the_declared_providers:{[t]
    .qt.qpipe.job.book_liquidity_1m.fresh[];
    .qt.qpipe.job.book_liquidity_1m.feed[.qt.qpipe.job.book_liquidity_1m.lp_a[.qt.qpipe.job.book_liquidity_1m.t0+0D00:00:10]];
    .qt.qpipe.job.book_liquidity_1m.feed[.qt.qpipe.job.book_liquidity_1m.upd[.qt.qpipe.job.book_liquidity_1m.t0+0D00:00:20;`LP_UNDECLARED;`fx;enlist 1.1000;enlist 9e6;enlist 1.1001;enlist 9e6]];
    .qpipe.job.book_liquidity_1m.close_ready .qt.qpipe.job.book_liquidity_1m.t0+0D00:01:05;
    b:.qt.qpipe.job.book_liquidity_1m.published[];
    .qunit.assertEquals[distinct b`venue;enlist `UQFDEPTH;"the declared provider's minute is published"];
    .qunit.assertEquals[count b;3;"one row per size, none for the undeclared source"];
    .qunit.assertEquals[count get `.qpipe.job.book_liquidity_1m.pending;0;"nothing is left held"]};

.qt.qpipe.job.book_liquidity_1m.test_two_providers_in_one_minute_are_two_rows_per_size:{[t]
    .qt.qpipe.job.book_liquidity_1m.fresh[];
    .qt.qpipe.job.book_liquidity_1m.feed[.qt.qpipe.job.book_liquidity_1m.lp_a[.qt.qpipe.job.book_liquidity_1m.t0+0D00:00:10]];
    .qt.qpipe.job.book_liquidity_1m.feed[.qt.qpipe.job.book_liquidity_1m.upd[.qt.qpipe.job.book_liquidity_1m.t0+0D00:00:20;`UQFFX;`fx;enlist 1.1000;enlist 9e6;enlist 1.1001;enlist 9e6]];
    .qpipe.job.book_liquidity_1m.close_ready .qt.qpipe.job.book_liquidity_1m.t0+0D00:01:05;
    b:.qt.qpipe.job.book_liquidity_1m.published[];
    .qunit.assertEquals[count b;6;"two providers, three sizes"];
    .qunit.assertEquals[asc distinct b`venue;`UQFDEPTH`UQFFX;"never merged into one book"]};

.qt.qpipe.job.book_liquidity_1m.test_a_book_exactly_on_the_minute_opens_the_next_window:{[t]
    .qt.qpipe.job.book_liquidity_1m.fresh[];
    .qt.qpipe.job.book_liquidity_1m.feed[.qt.qpipe.job.book_liquidity_1m.lp_a[.qt.qpipe.job.book_liquidity_1m.t0+0D00:00:59.999999999]];
    .qt.qpipe.job.book_liquidity_1m.feed[.qt.qpipe.job.book_liquidity_1m.lp_a[.qt.qpipe.job.book_liquidity_1m.t0+0D00:01:00]];
    .qpipe.job.book_liquidity_1m.close_ready .qt.qpipe.job.book_liquidity_1m.t0+0D00:03:00;
    b:.qt.qpipe.job.book_liquidity_1m.published[];
    .qunit.assertEquals[asc distinct b`bar_start;.qt.qpipe.job.book_liquidity_1m.t0,.qt.qpipe.job.book_liquidity_1m.t0+0D00:01:00;"[from;to): the boundary book belongs to the minute that starts there"]};

.qt.qpipe.job.book_liquidity_1m.test_a_book_within_the_lateness_amends_its_minute:{[t]
    .qt.qpipe.job.book_liquidity_1m.fresh[];
    .qt.qpipe.job.book_liquidity_1m.feed[.qt.qpipe.job.book_liquidity_1m.lp_a[.qt.qpipe.job.book_liquidity_1m.t0+0D00:00:10]];
    `.qt.qpipe.job.book_liquidity_1m.clock set .qt.qpipe.job.book_liquidity_1m.t0+0D00:01:03;
    .qt.qpipe.job.book_liquidity_1m.feed[.qt.qpipe.job.book_liquidity_1m.upd[.qt.qpipe.job.book_liquidity_1m.t0+0D00:00:50;`UQFDEPTH;`fx;enlist 1.2000;enlist 1e6;enlist 1.2001;enlist 1e6]];
    .qpipe.job.book_liquidity_1m.close_ready .qt.qpipe.job.book_liquidity_1m.t0+0D00:01:05;
    b:`req_size xasc .qt.qpipe.job.book_liquidity_1m.published[];
    .qunit.assertEquals[first b`snapshots;2;"the late book is in the average"];
    .qunit.assertEquals[count .qpipe.job.book_liquidity_1m.dropped;0;"nothing dropped"]};

/ The live job sets an undeclared source aside (#3199); a backfilled window would stay covered without its rows, so it is refused by name.
.qt.qpipe.job.book_liquidity_1m.test_the_backfill_refuses_a_window_with_an_undeclared_source:{[t]
    u:.qt.qpipe.job.book_liquidity_1m.upd[.qt.qpipe.job.book_liquidity_1m.t0+0D00:00:20;;;enlist 1.1;enlist 1e6;enlist 1.2;enlist 1e6];
    a:.qt.qpipe.job.book_liquidity_1m.lp_a[.qt.qpipe.job.book_liquidity_1m.t0+0D00:00:10];
    .qunit.assertThrows[.qpipe.job.hdb_book_liquidity_1m_backfill.minutes;a,u[`LP_X;`fx];"venue: no ladder kind declared for venue LP_X - declare it*";"an undeclared FX source"];
    .qunit.assertEquals[count .qpipe.job.hdb_book_liquidity_1m_backfill.minutes a,u[`some_exchange;`crypto],u[`;`fx],update ask_sizes:enlist 0#0f from u[`LP_X;`fx];3;"nor does another market's source, a row naming none, or a malformed book no minute is made of"]};

.qt.qpipe.job.book_liquidity_1m.test_a_book_after_its_minute_is_out_is_dropped_live_but_counted_by_the_backfill:{[t]
    .qt.qpipe.job.book_liquidity_1m.fresh[];
    late:.qt.qpipe.job.book_liquidity_1m.upd[.qt.qpipe.job.book_liquidity_1m.t0+0D00:00:50;`UQFDEPTH;`fx;enlist 1.2000;enlist 1e6;enlist 1.2001;enlist 1e6];
    .qt.qpipe.job.book_liquidity_1m.feed[.qt.qpipe.job.book_liquidity_1m.lp_a[.qt.qpipe.job.book_liquidity_1m.t0+0D00:00:10]];
    `.qt.qpipe.job.book_liquidity_1m.clock set .qt.qpipe.job.book_liquidity_1m.t0+0D00:01:06;
    .qpipe.job.book_liquidity_1m.close_ready .qt.qpipe.job.book_liquidity_1m.clock;
    .qt.qpipe.job.book_liquidity_1m.feed[late];
    .qpipe.job.book_liquidity_1m.close_ready .qt.qpipe.job.book_liquidity_1m.t0+0D00:09:00;
    live:`req_size xasc .qt.qpipe.job.book_liquidity_1m.published[];
    .qunit.assertEquals[first live`snapshots;1;"the published minute stands without it"];
    d:.qpipe.job.book_liquidity_1m.dropped;
    .qunit.assertEquals[(count d;first d`reason);(1;`late);"and the late book is in the dropped ledger"];
    / the backfill reads the whole window, so it counts the book the live job dropped
    both:.qt.qpipe.job.book_liquidity_1m.lp_a[.qt.qpipe.job.book_liquidity_1m.t0+0D00:00:10],late;
    redone:`req_size xasc .qt.qpipe.job.book_liquidity_1m.twin[both];
    .qunit.assertEquals[first redone`snapshots;2;"the backfill replaces the live minute with one that includes it"]};

/ The twin's calculation on market_data rows: the columns its source reads, and no bar_start.
.qt.qpipe.job.book_liquidity_1m.twin:{[rows]
    r:.qetl.transform.apply[`hdb_book_liquidity_1m;enlist[`books]!enlist `source_time`sym`venue`market`bid_prices`bid_sizes`ask_prices`ask_sizes#rows];
    (cols .qetl.plant.published `book_liquidity_1m) # r}

.qt.qpipe.job.book_liquidity_1m.test_streaming_and_backfill_agree_on_the_same_books_and_windows:{[t]
    .qt.qpipe.job.book_liquidity_1m.fresh[];
    rows:raze (.qt.qpipe.job.book_liquidity_1m.lp_a[.qt.qpipe.job.book_liquidity_1m.t0+0D00:00:10];
        .qt.qpipe.job.book_liquidity_1m.upd[.qt.qpipe.job.book_liquidity_1m.t0+0D00:00:20;`UQFFX;`fx;1.1005 1.1004;3e6 3e6;1.1007 1.1008;3e6 3e6];
        .qt.qpipe.job.book_liquidity_1m.upd[.qt.qpipe.job.book_liquidity_1m.t0+0D00:00:35;`UQFDEPTH;`fx;enlist 1.0998;enlist 5e5;`float$();`float$()];
        .qt.qpipe.job.book_liquidity_1m.lp_a[.qt.qpipe.job.book_liquidity_1m.t0+0D00:01:10];
        .qt.qpipe.job.book_liquidity_1m.upd[.qt.qpipe.job.book_liquidity_1m.t0+0D00:01:20;`UQFFX;`fx;`float$();`float$();`float$();`float$()]);
    / the stream sees them in two arrival orders; the backfill sees them whole
    .qt.qpipe.job.book_liquidity_1m.feed[rows];
    .qpipe.job.book_liquidity_1m.close_ready .qt.qpipe.job.book_liquidity_1m.t0+0D00:09:00;
    live:`bar_start`sym`venue`req_size xasc .qt.qpipe.job.book_liquidity_1m.published[];
    redone:`bar_start`sym`venue`req_size xasc .qt.qpipe.job.book_liquidity_1m.twin[rows];
    .qunit.assertTrue[0<count live;"there is something to compare"];
    .qunit.assertEquals[count live;count redone;"the same rows"];
    .qunit.assertEquals[0;count .qetl.transform.differences[redone;live];"the same numbers, within the transform float tolerance"];
    .qt.qpipe.job.book_liquidity_1m.fresh[];
    .qt.qpipe.job.book_liquidity_1m.feed[reverse rows];
    .qpipe.job.book_liquidity_1m.close_ready .qt.qpipe.job.book_liquidity_1m.t0+0D00:09:00;
    .qunit.assertEquals[0;count .qetl.transform.differences[redone;`bar_start`sym`venue`req_size xasc .qt.qpipe.job.book_liquidity_1m.published[]];"and in any arrival order"]};

.qt.qpipe.job.book_liquidity_1m.test_the_transform_output_is_the_published_plant_shape:{[t]
    out:.qetl.transform.apply[`book_liquidity_1m;first[(.qetl.transform.def[`book_liquidity_1m])`examples]`inputs];
    .qunit.assertEquals[0#out;.qetl.plant.published `book_liquidity_1m;"the transform's output is the plant table, minus time"]};

/ --- the twin's quality check (#2882) -------------------------------------

/ The twin's minutes over its source's fixture: rows the check passes.
.qt.qpipe.job.book_liquidity_1m.twin_minutes:{[]
    .qpipe.job.hdb_book_liquidity_1m_backfill.minutes .qpipe.source.hdb_market_data.fixture[]}

/ The check's verdict on the fixture's minutes with row 0 amended by f.
.qt.qpipe.job.book_liquidity_1m.check_with:{[f]
    m:.qt.qpipe.job.book_liquidity_1m.twin_minutes[];
    .qpipe.job.hdb_book_liquidity_1m_backfill.quality_check (enlist f first m),1_m}

/ What the check returns for n offending rows.
.qt.qpipe.job.book_liquidity_1m.refused:{[n]
    ([] check:enlist `liquidity_range; status:enlist `fail;
        detail:enlist string[n]," row(s) with more observations than snapshots, a quantity outside [0; req_size] or a ratio outside [0; 1]")}

.qt.qpipe.job.book_liquidity_1m.test_the_twin_check_passes_its_fixture_and_a_row_at_the_bounds:{[t]
    .qunit.assertEquals[count .qpipe.job.hdb_book_liquidity_1m_backfill.quality_check .qt.qpipe.job.book_liquidity_1m.twin_minutes[];0;
        "the fixture's minutes pass"];
    at_bounds:{[r] r[`bid_qty]:r`req_size; r[`ask_obs]:r`snapshots; r[`bid_full_ratio]:1f; r[`ask_full_ratio]:0f; r};
    .qunit.assertEquals[count .qt.qpipe.job.book_liquidity_1m.check_with at_bounds;0;
        "a quantity of exactly req_size, observations equal to snapshots and ratios of 0 and 1 pass"];
    / a mean of floats can land an ulp over its bound: the slack lets it through
    an_ulp_over:{[r] r[`ask_qty]:r[`req_size]*1+1e-12; r[`ask_full_ratio]:1+1e-12; r};
    .qunit.assertEquals[count .qt.qpipe.job.book_liquidity_1m.check_with an_ulp_over;0;
        "a hair over req_size or 1 passes"]};

.qt.qpipe.job.book_liquidity_1m.test_the_twin_check_refuses_more_observations_than_snapshots:{[t]
    .qunit.assertEquals[.qt.qpipe.job.book_liquidity_1m.check_with {[r] r[`bid_obs]:1+r`snapshots; r};
        .qt.qpipe.job.book_liquidity_1m.refused 1;"bid_obs over snapshots"];
    .qunit.assertEquals[.qt.qpipe.job.book_liquidity_1m.check_with {[r] r[`ask_obs]:1+r`snapshots; r};
        .qt.qpipe.job.book_liquidity_1m.refused 1;"ask_obs over snapshots"]};

.qt.qpipe.job.book_liquidity_1m.test_the_twin_check_refuses_a_quantity_outside_the_request:{[t]
    .qunit.assertEquals[.qt.qpipe.job.book_liquidity_1m.check_with {[r] r[`bid_qty]:1.001*r`req_size; r};
        .qt.qpipe.job.book_liquidity_1m.refused 1;"bid_qty over req_size"];
    .qunit.assertEquals[.qt.qpipe.job.book_liquidity_1m.check_with {[r] r[`ask_qty]:-1f; r};
        .qt.qpipe.job.book_liquidity_1m.refused 1;"a negative ask_qty"]};

.qt.qpipe.job.book_liquidity_1m.test_the_twin_check_refuses_a_ratio_outside_zero_one:{[t]
    .qunit.assertEquals[.qt.qpipe.job.book_liquidity_1m.check_with {[r] r[`bid_full_ratio]:1.5; r};
        .qt.qpipe.job.book_liquidity_1m.refused 1;"a ratio of 1.5"];
    .qunit.assertEquals[.qt.qpipe.job.book_liquidity_1m.check_with {[r] r[`ask_full_ratio]:-0.1; r};
        .qt.qpipe.job.book_liquidity_1m.refused 1;"a negative ratio"]};

/ An operator sets the sizes with no setter to check them: whole numbers price as floats, live and backfilled, and a value that is no list of
/ positive numbers is said once and the last usable sizes kept live - and refused by the backfill, which would replace stored rows.
.qt.qpipe.job.book_liquidity_1m.test_sizes_set_as_whole_numbers_or_to_nonsense_do_not_stop_the_job:{[t]
    minute:{[]
        .qt.qpipe.job.book_liquidity_1m.fresh[];
        .qt.qpipe.job.book_liquidity_1m.feed .qt.qpipe.job.book_liquidity_1m.lp_a .qt.qpipe.job.book_liquidity_1m.t0+0D00:00:10;
        .qpipe.job.book_liquidity_1m.on_endofday 2026.10.09;
        exec req_size from .qt.qpipe.job.book_liquidity_1m.published[]};
    twin:{[] distinct exec req_size from .qetl.transform.apply[`hdb_book_liquidity_1m;enlist[`books]!enlist 5#.qpipe.source.hdb_market_data.fixture[]]};
    `.qpipe.transform.book_liquidity_1m.sizes set 1000000 5000000 25000000;
    .qunit.assertEquals[(minute[];twin[]);2#enlist 1e6 5e6 25e6;"whole numbers, live and in the twin"];
    `.qpipe.transform.book_liquidity_1m.sizes set 2000000;
    .qunit.assertEquals[minute[];enlist 2e6;"one size is a list of one"];
    `.qpipe.transform.book_liquidity_1m.sizes set 1e6 0n;
    lines:.qt.support.captured_log[0b;{[m;u] m[]; m[]}[minute]];
    .qunit.assertEquals[count lines where lines[;2] like "the sizes set are not one or more positive numbers*";1;"nonsense is said once"];
    .qunit.assertEquals[minute[];enlist 2e6;"and the last usable sizes stand"];
    .qunit.assertThrows[twin;::;"*book_liquidity_1m.sizes is not one or more positive, finite numbers - a backfill replaces the window's rows*";"the backfill refuses the window"];
    .qunit.assertEquals[count each .qpipe.transform.book_liquidity_1m.usable_sizes each (0W 1;0N 0Wi;1 0Wh;1 0we;1 0w;0 1;1 0N;`long$();`a);9#0;"an infinity of any type is no size, nor zero, a null, nothing or a name"]};
