// test_normalized_rebuild.q - a date of `market_data` (and the generic rebuild, shown on `executions`) rebuilt from the normalizer's source tables
// (.qetl.job.stream.normalizer.rebuild_date, src/etl/core/normalizer_rebuild.q; the workers in workers/hdb_*_rebuild_backfill.q, #3566).
// .
// No HDB: the read the rebuild makes is replaced by one over in-memory source tables, which also records each read, so what is proven is
// everything on this side of it: which tables and syms are read, how a chunk is mapped, and what comes back.
// The day is 2026.10.09. Every expected row is worked from the normalizer's mappings (src/etl/streaming/executions.q).

.qt.qetl.normalizer_rebuild.t:2026.10.09D10:00:00.000000000

/ The source tables of the day. Two syms in trades, one in crypto_trades (the second row has no source stamp), a filled order and a cancelled
/ one - the cancelled is dropped by the mapping - and a filled order of another sym.
.qt.qetl.normalizer_rebuild.tables:{[]
    t:.qt.qetl.normalizer_rebuild.t;
    `trades`crypto_trades`orders!(
        ([] time:t+0D00:00:00.5 0D00:05:00.5; sym:`EURUSD`GBPUSD; side:1 -1j; price:1.085 1.3; size:1e6 2e6; pip_factor:2#10000j; fill_id:("f1";"f2"));
        ([] time:t+0D00:01:00.5 0D00:02:00.5; source_time:(t+0D00:01:00;0Np); sym:`BTCUSD`BTCUSD; venue:2#`binance; side:1 -1j; price:61999 62001f;
            size:0.5 2f; fee:1.5 0.1; fee_ccy:2#`USD; fill_id:("x1";"x2"));
        ([] time:t+0D00:03:00.5 0D00:03:30.5 0D00:04:00.5; order_id:7 8 9j; sym:`EURUSD`EURUSD`GBPUSD; book:`b1`b1`b2; product:3#`spot; side:1 1 -1j;
            size:3e6 1e6 4e6; price:1.09 1.1 1.31; order_status:`filled`cancelled`filled))}

.qt.qetl.normalizer_rebuild.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status-normalized-rebuild"];
    system"mkdir -p build/test-status-normalized-rebuild";
    }

.qt.qetl.normalizer_rebuild.reads:()
.qt.qetl.normalizer_rebuild.hidden:`symbol$()
.qt.qetl.normalizer_rebuild.saved:()
.qt.qetl.normalizer_rebuild.saved_dates:()
.qt.qetl.normalizer_rebuild.saved_io:()
.qt.qetl.normalizer_rebuild.root:hsym `$"build/test-normalized-rebuild/hdb"
.qt.qetl.normalizer_rebuild.fail_sym:`
.qt.qetl.normalizer_rebuild.calls:()
.qt.qetl.normalizer_rebuild.dates:enlist 2026.10.09

/ A read over the tables above: the window on time, the syms asked for, the columns named. Each call is recorded.
.qt.qetl.normalizer_rebuild.read:{[h;spec;a;b]
    syms:$[`syms in key spec; spec`syms; `symbol$()];
    if[(not null .qt.qetl.normalizer_rebuild.fail_sym) and (first syms)=.qt.qetl.normalizer_rebuild.fail_sym; '"read failed"];
    `.qt.qetl.normalizer_rebuild.reads set .qt.qetl.normalizer_rebuild.reads,enlist (spec`table;spec`columns;syms);
    r:$[spec[`table] in .qt.qetl.normalizer_rebuild.hidden; 0#(.qt.qetl.normalizer_rebuild.tables[]) spec`table; (.qt.qetl.normalizer_rebuild.tables[]) spec`table];
    r:select from r where time>=a, time<b;
    if[count syms; r:select from r where sym in syms];
    (spec`columns)#r}

.qt.qetl.normalizer_rebuild.setUp_stub:{[]
    `.qt.qetl.normalizer_rebuild.reads set ();
    `.qt.qetl.normalizer_rebuild.hidden set `symbol$();
    `.qt.qetl.normalizer_rebuild.fail_sym set `;
    `.qt.qetl.normalizer_rebuild.saved set .qetl.job.stream.normalizer.read;
    `.qetl.job.stream.normalizer.read set .qt.qetl.normalizer_rebuild.read;
    `.qt.qetl.normalizer_rebuild.saved_dates set .qetl.job.stream.normalizer.partition_dates;
    `.qt.qetl.normalizer_rebuild.dates set enlist 2026.10.09;
    `.qetl.job.stream.normalizer.partition_dates set {[h] .qt.qetl.normalizer_rebuild.dates};
    system"rm -rf build/test-normalized-rebuild";
    system"mkdir -p build/test-normalized-rebuild/hdb";
    `.qt.qetl.normalizer_rebuild.saved_io set .qetl.io.default;
    `.qetl.io.default set .qetl.io.hdb[.qt.qetl.normalizer_rebuild.root;`time];
    `.qetl.io.streams set (`symbol$())!();
    `.qetl.io.streamed set 0#.qetl.io.streamed;
    `.qt.qetl.normalizer_rebuild.calls set ();
    .qetl.io.holding:`symbol$();
    }

.qt.qetl.normalizer_rebuild.tearDown_stub:{[]
    `.qetl.job.stream.normalizer.read set .qt.qetl.normalizer_rebuild.saved;
    `.qetl.job.stream.normalizer.partition_dates set .qt.qetl.normalizer_rebuild.saved_dates;
    `.qetl.io.default set .qt.qetl.normalizer_rebuild.saved_io;
    }

.qt.qetl.normalizer_rebuild.from:2026.10.09D00:00:00.000000000
.qt.qetl.normalizer_rebuild.to:2026.10.10D00:00:00.000000000
.qt.qetl.normalizer_rebuild.day:2026.10.09

/ The fetch: stream the date and return its marker.
.qt.qetl.normalizer_rebuild.fetch:{[name;worker]
    .qetl.job.stream.normalizer.rebuild_stream[$[name=`executions;`hdb_executions_sources;`hdb_market_data_sources];0i;.qt.qetl.normalizer_rebuild.from;.qt.qetl.normalizer_rebuild.to]}

/ The publish: commit what the fetch streamed, through the worker's own io manager.
.qt.qetl.normalizer_rebuild.publish:{[name;marker]
    (.qetl.io.default`write_keyed)[name;marker;`range_from`range_to`on_conflict!(.qt.qetl.normalizer_rebuild.from;.qt.qetl.normalizer_rebuild.to;`replace)]}

/ The date as the HDB holds it, plain.
.qt.qetl.normalizer_rebuild.read_date:{[name]
    part:hsym `$(.qetl.io.part_path[.qt.qetl.normalizer_rebuild.root;.qt.qetl.normalizer_rebuild.day;name]),"/";
    if[()~key part; :()];
    .qetl.io.with_domains[.qt.qetl.normalizer_rebuild.root;enlist part;{[part] .qetl.io.desym select from get part};enlist part]}

/ A live executions date written by another worker (XNAS, sym AAPL) and one row of the old normalizer output the sources no longer hold.
.qt.qetl.normalizer_rebuild.seed_live:{[]
    t:.qt.qetl.normalizer_rebuild.t;
    xnas:([] time:enlist t+0D02:00:00; source_time:enlist t+0D02:00:00; sym:enlist `AAPL; venue:enlist `XNAS; side:enlist 1j; size:enlist 10f; price:enlist 271.5; fee:enlist 0f; fee_ccy:enlist `USD; fill_id:enlist "e1"; book:enlist `; product:enlist `; clock:enlist `venue);
    stale:update sym:`EURUSD, venue:`fx, time:t+0D07:00:00, source_time:t+0D07:00:00, fill_id:enlist "stale" from xnas;
    id:.qetl.io.stream_open[.qt.qetl.normalizer_rebuild.root;`executions;.qt.qetl.normalizer_rebuild.day];
    .qetl.io.stream_append[id;xnas];
    .qetl.io.stream_append[id;stale];
    .qetl.io.stream_commit id}

/ The date's fills as the normalizer gives them, each with the plant `time` of its source row.
.qt.qetl.normalizer_rebuild.expected:{[]
    t:.qt.qetl.normalizer_rebuild.t;
    ([] time:t+0D00:00:00.5 0D00:01:00.5 0D00:02:00.5 0D00:03:00.5 0D00:04:00.5 0D00:05:00.5;
        source_time:t+0D00:00:00.5 0D00:01:00 0D00:02:00.5 0D00:03:00.5 0D00:04:00.5 0D00:05:00.5;
        sym:`EURUSD`BTCUSD`BTCUSD`EURUSD`GBPUSD`GBPUSD; venue:`fx`binance`binance`fx`fx`fx; side:1 1 -1 1 -1 -1j;
        size:1000000 0.5 2 3000000 4000000 2000000f; price:1.085 61999 62001 1.09 1.31 1.3; fee:0 1.5 0.1 0 0 0f; fee_ccy:(`;`USD;`USD;`;`;`);
        fill_id:("f1";"x1";"x2";.qetl.coerce.id_text 7j;.qetl.coerce.id_text 9j;"f2"); book:(`;`;`;`b1;`b2;`); product:(`;`;`;`spot;`spot;`);
        clock:`receipt`venue`receipt`receipt`receipt`receipt)}

/ the rebuilt rows of the date, in the declared order: sym ascending, then time; each with its source row's time
.qt.qetl.normalizer_rebuild.rebuilt_rows:{[]
    `sym`time xasc .qt.qetl.normalizer_rebuild.expected[]}

.qt.qetl.normalizer_rebuild.test_a_streamed_date_is_the_union_of_its_sources_mapped_with_their_own_time:{[t]
    m:.qt.qetl.normalizer_rebuild.fetch[`executions;`hdb_executions_rebuild_backfill];
    .qunit.assertEquals[count m;1;"the fetch hands the framework a marker, not the date"];
    .qunit.assertEquals[()~.qt.qetl.normalizer_rebuild.read_date`executions;1b;"and has written nothing live: the date is committed in the publish phase"];
    n:.qt.qetl.normalizer_rebuild.publish[`executions;m];
    .qunit.assertEquals[n;6;"six fills; the cancelled order is dropped by the mapping, not by the rebuild"];
    .qunit.assertEquals[.qt.qetl.normalizer_rebuild.read_date`executions;.qt.qetl.normalizer_rebuild.rebuilt_rows[];"in the plant's columns, sorted, each row with its source row's time"]};

/ a rebuilt row is the row normalize gives
.qt.qetl.normalizer_rebuild.test_a_rebuilt_row_is_the_row_normalize_gives:{[t]
    tb:.qt.qetl.normalizer_rebuild.tables[];
    live:raze {[tb;s] .qetl.job.stream.normalizer.normalize[`executions;s;tb s]}[tb] each `trades`crypto_trades`orders;
    .qt.qetl.normalizer_rebuild.publish[`executions;.qt.qetl.normalizer_rebuild.fetch[`executions;`hdb_executions_rebuild_backfill]];
    r:.qt.qetl.normalizer_rebuild.read_date`executions;
    .qunit.assertEquals[`source_time xasc delete time from r;`source_time xasc live;"normalize's rows, whatever order they came in"]};

/ the rows of a partition another worker fills survive, and a row of the old date the sources no longer hold does not
.qt.qetl.normalizer_rebuild.test_the_rows_of_another_workers_venue_partition_survive_a_rebuild:{[t]
    .qt.qetl.normalizer_rebuild.seed_live[];
    .qunit.assertEquals[count .qt.qetl.normalizer_rebuild.read_date`executions;2;"a live date of an XNAS fill and a stale one"];
    .qt.qetl.normalizer_rebuild.publish[`executions;.qt.qetl.normalizer_rebuild.fetch[`executions;`hdb_executions_rebuild_backfill]];
    r:.qt.qetl.normalizer_rebuild.read_date`executions;
    .qunit.assertEquals[exec fill_id from r where venue=`XNAS;enlist "e1";"the XNAS fill is still there, untouched"];
    .qunit.assertEquals[count select from r where fill_id~\:"stale";0;"the stale fx row is gone"];
    .qunit.assertEquals[7;count r;"six rebuilt fills and the XNAS one"];
    .qunit.assertEquals[r`sym;asc r`sym;"in ascending runs, the spared sym among them"];
    sy:get hsym `$(.qetl.io.part_path[.qt.qetl.normalizer_rebuild.root;.qt.qetl.normalizer_rebuild.day;`executions]),"/sym";
    .qunit.assertEquals[attr sy;`p;"with p# on sym"]};

/ a venue the sources made nothing of cannot be told from another producer's: its rows stay, and the log names it. One they did make is
/ replaced whole, though its old row (sym AAA) comes before any new row of it (BTCUSD's is binance's): the second pass
.qt.qetl.normalizer_rebuild.test_a_venue_the_sources_made_nothing_of_is_kept_and_named:{[t]
    .qt.qetl.normalizer_rebuild.seed_live[];
    old:.qt.qetl.normalizer_rebuild.read_date`executions;
    rows:`sym`time xasc (update sym:`AAA from select from old where venue=`fx),update sym:`ZZZ, venue:`GONE from select from old where venue=`fx;
    id:.qetl.io.stream_open[.qt.qetl.normalizer_rebuild.root;`executions;.qt.qetl.normalizer_rebuild.day];
    {[id;rows;s] .qetl.io.stream_append[id;select from rows where sym=s]}[id;rows] each `AAA`ZZZ;
    .qetl.io.stream_commit id;
    lines:.qt.support.captured_log[0b;{[u] .qt.qetl.normalizer_rebuild.publish[`executions;.qt.qetl.normalizer_rebuild.fetch[`executions;`hdb_executions_rebuild_backfill]]}];
    r:.qt.qetl.normalizer_rebuild.read_date`executions;
    .qunit.assertEquals[(count r;exec sym from r where venue=`GONE;`AAA in r`sym);(7;enlist `ZZZ;0b);"the six rebuilt fills and GONE's; fx's stale row went"];
    w:lines where lines[;2] like "rebuild: the date holds rows of partitions its sources made none of*";
    .qunit.assertEquals[(last first w)`partitions;enlist `GONE;"and GONE is named, alone"]};

/ A stored date in an older layout (no `clock` column) is rebuilt as any other where the sources make every venue it holds, even one whose old
/ row comes first; where it holds another producer's rows, which cannot be carried into today's layout, it is refused and left as it was.
.qt.qetl.normalizer_rebuild.test_a_date_short_of_a_column_is_rebuilt_unless_another_producers_rows_need_it:{[t]
    old:{[] d:.qetl.io.part_path[.qt.qetl.normalizer_rebuild.root;.qt.qetl.normalizer_rebuild.day;`executions]; hdel hsym `$d,"/clock"; (hsym `$d,"/.d") set get[hsym `$d,"/.d"] except `clock};
    .qt.qetl.normalizer_rebuild.seed_live[]; old[];
    before:.qt.qetl.normalizer_rebuild.read_date`executions;
    .qunit.assertThrows[.qt.qetl.normalizer_rebuild.fetch[;`hdb_executions_rebuild_backfill];`executions;"rebuild: 2026.10.09 of executions holds rows of XNAS, which its sources do not make, in an older layout (column clock) - run `uqs data check --apply`*";"refused, naming whose rows, the column and the remedy"];
    .qunit.assertEquals[(.qt.qetl.normalizer_rebuild.read_date`executions;count .qetl.io.streams);(before;0);"the date is as it was, and no stream is open"];
    / fx's stale row alone, under a sym before every rebuilt one
    id:.qetl.io.stream_open[.qt.qetl.normalizer_rebuild.root;`executions;.qt.qetl.normalizer_rebuild.day];
    .qetl.io.stream_append[id;update sym:`AAA from select from (update clock:`venue from before) where venue=`fx];
    .qetl.io.stream_commit id; old[];
    .qt.qetl.normalizer_rebuild.publish[`executions;.qt.qetl.normalizer_rebuild.fetch[`executions;`hdb_executions_rebuild_backfill]];
    .qunit.assertEquals[.qt.qetl.normalizer_rebuild.read_date`executions;.qt.qetl.normalizer_rebuild.rebuilt_rows[];"rebuilt whole, in today's layout"]};

/ A date with no `venue` column cannot say whose rows it holds; one with no row needs no answer.
.qt.qetl.normalizer_rebuild.test_a_date_with_no_venue_column_is_refused_by_name:{[t]
    .qt.qetl.normalizer_rebuild.seed_live[];
    d:.qetl.io.part_path[.qt.qetl.normalizer_rebuild.root;.qt.qetl.normalizer_rebuild.day;`executions];
    hdel hsym `$d,"/venue"; (hsym `$d,"/.d") set get[hsym `$d,"/.d"] except `venue;
    .qunit.assertThrows[.qt.qetl.normalizer_rebuild.fetch[;`hdb_executions_rebuild_backfill];`executions;"stream: 2026.10.09 of executions has no column venue, so whose rows it holds cannot be told*";"refused"]};

/ two or more spared partitions were put in the functional where unenlisted, so q applied one symbol to the other ('XNAS)
.qt.qetl.normalizer_rebuild.test_a_rebuild_spares_two_partitions_alike:{[t]
    .qt.qetl.normalizer_rebuild.seed_live[];
    was:.qetl.coverage.partitions_of;
    `.qetl.coverage.partitions_of set {[d] distinct (.qt.qetl.normalizer_rebuild.was[d]),`XLON};
    `.qt.qetl.normalizer_rebuild.was set was;
    r:@[{.qt.qetl.normalizer_rebuild.publish[`executions;.qt.qetl.normalizer_rebuild.fetch[`executions;`hdb_executions_rebuild_backfill]]};::;{[e] "ERROR: ",e}];
    `.qetl.coverage.partitions_of set was;
    .qunit.assertEquals[r;7;"the rebuild commits all seven rows, not a bare symbol error"];
    .qunit.assertEquals[count .qt.qetl.normalizer_rebuild.read_date`executions;7;"six rebuilt fills and the XNAS one"]};

/ at most one sym chunk is in memory at a time: every append is one sym's rows
.qt.qetl.normalizer_rebuild.test_no_more_than_one_sym_is_ever_appended_at_a_time:{[t]
    `.qt.qetl.normalizer_rebuild.counts set `long$();
    m:.qetl.io.default;
    st:m`stream;
    rec:{[f;id;c] .qt.qetl.normalizer_rebuild.counts,:enlist count c; f[id;c]}[st`append];
    `.qetl.io.default set @[m;`stream;:;@[st;`append;:;rec]];
    .qt.qetl.normalizer_rebuild.publish[`executions;.qt.qetl.normalizer_rebuild.fetch[`executions;`hdb_executions_rebuild_backfill]];
    .qunit.assertEquals[count .qt.qetl.normalizer_rebuild.counts;3;"one append per sym"];
    .qunit.assertEquals[max .qt.qetl.normalizer_rebuild.counts;2;"none larger than the largest sym's rows"];
    .qunit.assertEquals[sum .qt.qetl.normalizer_rebuild.counts;6;"and together the date"]};

.qt.qetl.normalizer_rebuild.counts:`long$()

/ a failure part way leaves the old date as it was, with no claim or staging left
.qt.qetl.normalizer_rebuild.test_a_failure_part_way_leaves_the_live_date_intact:{[t]
    .qt.qetl.normalizer_rebuild.seed_live[];
    before:.qt.qetl.normalizer_rebuild.read_date`executions;
    `.qt.qetl.normalizer_rebuild.fail_sym set `GBPUSD;
    .qunit.assertThrows[.qt.qetl.normalizer_rebuild.fetch[;`hdb_executions_rebuild_backfill];`executions;"*read failed*";"the read of the third sym fails"];
    .qunit.assertEquals[.qt.qetl.normalizer_rebuild.read_date`executions;before;"the live date is as it was"];
        .qunit.assertEquals[count .qetl.io.streams;0;"no stream is left open"];
    .qunit.assertEquals[count .qetl.io.claim_entries .qetl.io.hdb_claims .qt.qetl.normalizer_rebuild.root;0;"nor a claim"];
    .qunit.assertEquals[()~key hsym `$.qetl.io.staged[.qt.qetl.normalizer_rebuild.root;`new;.qt.qetl.normalizer_rebuild.day;`executions];1b;"nor staging"]};

/ the claim is held from the fetch to the commit: another holder of the table is refused meanwhile
.qt.qetl.normalizer_rebuild.test_a_concurrent_writer_is_blocked_until_the_commit:{[t]
    r:.qt.qetl.normalizer_rebuild.root;
    other:"J"$first system"ps -o ppid= -p ",string .z.i;
    m:.qt.qetl.normalizer_rebuild.fetch[`executions;`hdb_executions_rebuild_backfill];
    .qunit.assertThrows[{[a] .qetl.io.claim_take[a 0;enlist `$"executions/*";0D;a 1]};(r;other);"*could not claim*";"between fetch and publish another writer of executions waits"];
    .qt.qetl.normalizer_rebuild.publish[`executions;m];
    .qetl.io.claim_give .qetl.io.claim_take[r;enlist `$"executions/*";0D;other];
    .qunit.assertTrue[1b;"after the commit the table is free"]};

/ the deployment's reload hook is told once after a commit, through the writer's own finish, and nothing finished after an abort
.qt.qetl.normalizer_rebuild.test_the_reload_hook_is_told_once_after_a_commit_and_not_after_an_abort:{[t]
    `.qetl.io.default set .qetl.io.default,enlist[`on_ready]!enlist {[s] `.qt.qetl.normalizer_rebuild.calls set .qt.qetl.normalizer_rebuild.calls,enlist s; 1b};
    .qt.qetl.normalizer_rebuild.publish[`executions;.qt.qetl.normalizer_rebuild.fetch[`executions;`hdb_executions_rebuild_backfill]];
    .qunit.assertEquals[count .qt.qetl.normalizer_rebuild.calls;0;"a commit alone tells nobody: the run's finish does, as for any write"];
    .qetl.io.finish .qetl.io.default;
    .qunit.assertEquals[count .qt.qetl.normalizer_rebuild.calls;1;"the hook is called once"];
    .qunit.assertEquals[(first .qt.qetl.normalizer_rebuild.calls)`finished`final;(1;1b);"told one date is finished, at the run's end"];
    .qunit.assertTrue[(.qetl.io.due[`dirty`last!(0b;0Np);first .qt.qetl.normalizer_rebuild.calls;.z.p;0D])`act;"so the deployment reloads"];
    `.qt.qetl.normalizer_rebuild.calls set ();
    .qt.qetl.normalizer_rebuild.fetch[`executions;`hdb_executions_rebuild_backfill];
    .qetl.io.finish .qetl.io.default;
    .qunit.assertEquals[(first .qt.qetl.normalizer_rebuild.calls)`finished;0;"a stream never committed finishes nothing: the run's finish aborts it"];
    .qunit.assertFalse[(.qetl.io.due[`dirty`last!(0b;0Np);first .qt.qetl.normalizer_rebuild.calls;.z.p;0D])`act;"so the deployment does not reload"];
    .qunit.assertEquals[count .qetl.io.streams;0;"and no stream, claim or staging is left"]};

/ without the option a worker still gets the writer's refusal of a whole-date replace that would delete another partition's rows
.qt.qetl.normalizer_rebuild.test_a_worker_without_spare_by_still_gets_the_refusal:{[t]
    c:.qetl.job.bounded.worker_cfg;
    .qunit.assertEquals[.qetl.job.bounded.runtime.replace_unscoped `hdb_executions_rebuild_backfill;0b;"the rebuild worker spares them, so its replace is scoped"];
    `.qetl.job.bounded.worker_cfg set update spare_by:` from c where name=`hdb_executions_rebuild_backfill;
    r:@[.qetl.job.bounded.runtime.require_replace_scoped;`hdb_executions_rebuild_backfill;{x}];
    `.qetl.job.bounded.worker_cfg set c;
    .qunit.assertTrue[r like "*is also filled as partition XNAS*";"the same worker without spare_by is refused, naming the partition"]};

/ over IPC the HDB's own date list decides: a source with no rows that day passes, a date the HDB does not hold refuses
.qt.qetl.normalizer_rebuild.test_over_ipc_an_empty_source_day_passes_and_a_missing_date_is_refused:{[t]
    `.qt.qetl.normalizer_rebuild.hidden set enlist `orders;
    .qt.qetl.normalizer_rebuild.publish[`executions;.qt.qetl.normalizer_rebuild.fetch[`executions;`hdb_executions_rebuild_backfill]];
    .qunit.assertEquals[count .qt.qetl.normalizer_rebuild.read_date`executions;4;"orders holds no rows that day: a legitimately empty source, its fills are simply absent"];
    `.qt.qetl.normalizer_rebuild.dates set enlist 2026.10.08;
    .qunit.assertThrows[.qt.qetl.normalizer_rebuild.fetch[;`hdb_executions_rebuild_backfill];`executions;"*has no partition for 2026.10.09 in the HDB*";"a date the HDB lists no partition for is refused, naming the table and the date"];
        .qunit.assertEquals[count .qetl.io.streams;0;"before a stream is opened"]};

.qt.qetl.normalizer_rebuild.test_a_window_that_is_not_one_date_is_refused:{[t]
    f:{.qetl.job.stream.normalizer.rebuild_stream[`hdb_executions_sources;0i;2026.10.09D00:00:00.000000000;2026.10.09D12:00:00.000000000]};
    .qunit.assertThrows[f;::;"*window is one date*";"half a date is not replaced"]};

/ on a stack whose day rolls off UTC midnight the plant day's own window is the one date; UTC midnight is not
.qt.qetl.normalizer_rebuild.test_a_window_is_one_date_on_the_stack_calendar:{[t]
    saved:(.qetl.io.calendar;.qetl.io.native_day_fn);
    `.qetl.io.calendar set "off=7200000000000,adj=0";
    `.qetl.io.native_day_fn set {[times] `date$times+0D02};
    f:{[a;b] .qetl.job.stream.normalizer.rebuild_stream[`hdb_executions_sources;0i;a;b]};
    plant:.[f;(2026.10.08D22:00:00.000000000;2026.10.09D22:00:00.000000000);{[e] e}];
    utc:.[f;(2026.10.09D00:00:00.000000000;2026.10.10D00:00:00.000000000);{x}];
    `.qetl.io.calendar set saved 0; `.qetl.io.native_day_fn set saved 1;
    refused:{[r] $[10h=type r; r like "*window is one date*"; 0b]};
    .qunit.assertFalse[refused plant;"the plant day's window passes the window check"];
    .qunit.assertTrue[refused utc;"UTC midnight is not the plant day"]};

/ a process whose io manager cannot stream refuses, by name
.qt.qetl.normalizer_rebuild.test_an_io_manager_that_cannot_stream_is_refused:{[t]
    `.qetl.io.default set .qetl.io.memory;
    .qunit.assertThrows[.qt.qetl.normalizer_rebuild.fetch[;`hdb_executions_rebuild_backfill];`executions;"*needs a local HDB writer*";"memory cannot stream"]};

/ a normalizer declaring a replay key is refused, naming it
.qt.qetl.normalizer_rebuild.test_a_normalizer_that_declares_carry_is_refused_by_name:{[t]
    d:.qetl.job.stream.normalizer.def `executions;
    `.qetl.job.stream.normalizer.registry set .qetl.job.stream.normalizer.registry,enlist[`executions]!enlist enlist d,enlist[`carry]!enlist 1b;
    r:@[.qetl.job.stream.normalizer.require_rebuildable;`executions;{x}];
    `.qetl.job.stream.normalizer.registry set .qetl.job.stream.normalizer.registry,enlist[`executions]!enlist enlist d;
    .qunit.assertTrue[r like "rebuild: normalizer executions declares carry*";"names the normalizer and the key"]};

.qt.qetl.normalizer_rebuild.test_a_filtering_mapping_keeps_the_time_of_the_rows_it_keeps:{[t]
    tb:.qt.qetl.normalizer_rebuild.tables[]`orders;
    r:.qetl.job.stream.normalizer.rows_with_time[`executions;`orders;tb];
    .qunit.assertEquals[r`time;tb[`time] 0 2;"the cancelled order, in the middle, is dropped and each survivor keeps its own time"]};

/ the market_data worker rebuilds a date through the same road, and a second rebuild under a new version is idempotent
.qt.qetl.normalizer_rebuild.run_worker:{[w;v]
    .qt.support.reset_coverage_ledger[];
    w1:`$string[w],"1";
    setenv[`UQF_SOURCE_CRED_HDB;""];
    (get ` sv `.qpipe.job,w,`init)[`source_version`range_from`range_to!(v;2026.10.09D00:00:00.000000000;2026.10.10D00:00:00.000000000)];
    r:(get ` sv `.qpipe.job,w,`run)[];
    (get ` sv `.qpipe.job,w,`cleanup)[];
    r}

.qt.qetl.normalizer_rebuild.test_the_worker_replaces_the_date_and_a_second_rebuild_is_idempotent:{[t]
    `.qetl.io.default set .qetl.io.memory;
    .qetl.job.bounded.state.release_lock `hdb_market_data_rebuild_backfill;
    .qetl.job.bounded.state.clear_checkpoint `hdb_market_data_rebuild_backfill;
    fx:.qpipe.source.hdb_market_data_sources.fixture[];
    `market_data set 0#.qetl.plant.shape `market_data;
    / a live row of the date the sources no longer hold
    `market_data set (get `market_data),update time:2026.10.09D08:00:00, sym:`GONE from 1#fx;
    r1:.qt.qetl.normalizer_rebuild.run_worker[`hdb_market_data_rebuild_backfill;`v1];
    n1:count get `market_data;
    r2:.qt.qetl.normalizer_rebuild.run_worker[`hdb_market_data_rebuild_backfill;`v2];
    .qunit.assertEquals[(r1`state;r2`state);`completed`completed;"both runs complete"];
    .qunit.assertEquals[(get `market_data)`sym;fx`sym;"the date holds what the sources give: the row they no longer hold is replaced"];
    .qunit.assertEquals[n1;count get `market_data;"and a second rebuild, under a new version, leaves it as it was"]};

/ the marker passes the source's own contract: its fill_id was a generic list, refused as "type mismatch on fill_id (expected C)" on every window
.qt.qetl.normalizer_rebuild.test_the_marker_satisfies_the_source_contract:{[t]
    m:.qt.qetl.normalizer_rebuild.fetch[`executions;`hdb_executions_rebuild_backfill];
    .qetl.io.stream_drop .qt.qetl.normalizer_rebuild.root;
    .qunit.assertEquals[@[{.qetl.source.validate[`hdb_executions_sources;x]; ""};m;{x}];"";"validate takes the marker"]};

/ sources that held no row for the date fetch none, so the run's empty-source warning fires; the stream still replaces the date
.qt.qetl.normalizer_rebuild.test_a_date_whose_sources_held_nothing_fetches_no_row:{[t]
    `.qt.qetl.normalizer_rebuild.hidden set `trades`crypto_trades`orders;
    m:.qt.qetl.normalizer_rebuild.fetch[`executions;`hdb_executions_rebuild_backfill];
    .qunit.assertEquals[count m;0;"an empty fetch, not a one-row marker"];
    .qunit.assertEquals[.qt.qetl.normalizer_rebuild.publish[`executions;m];0;"and the date is replaced with nothing"]};

/ a dry run maps the date and writes nothing: no stream, claim, staging or sym file
.qt.qetl.normalizer_rebuild.test_a_dry_run_writes_nothing:{[t]
    saved:.qetl.cfg.override_values;
    .qetl.cfg.set_override[`mode;"dry_run"];
    m:@[.qt.qetl.normalizer_rebuild.fetch[;`hdb_executions_rebuild_backfill];`executions;{x}];
    `.qetl.cfg.override_values set saved;
    .qunit.assertEquals[count m;1;"the date is still read and mapped"];
    .qunit.assertEquals[count .qetl.io.streams;0;"no stream is opened"];
    .qunit.assertEquals[count .qetl.io.claim_entries .qetl.io.hdb_claims .qt.qetl.normalizer_rebuild.root;0;"nor a claim taken"];
    .qunit.assertEquals[key .qt.qetl.normalizer_rebuild.root;`symbol$();"and nothing is written to the HDB, its sym file included"]};

/ the normalizer's publish check is applied: what live withholds (on_fail `drop) is not stored by a rebuild
.qt.qetl.normalizer_rebuild.test_a_rebuild_withholds_what_the_publish_check_withholds:{[t]
    ob:([] time:3#.qt.qetl.normalizer_rebuild.t; sym:`EURUSD`GBPUSD`USDJPY; bid_prices:(1.0990 1.0980;1.1010 1.1;150 149.9);
        bid_sizes:(1e6 1e6;1e6 1e6;-1e6 1e6); ask_prices:(1.1000 1.1005;1.1000 1.1005;150.1 150.2); ask_sizes:(1e6 1e6;1e6 1e6;1e6 1e6));
    r:.qetl.job.stream.normalizer.rows_with_time[`market_data;`fx_orderbook;ob];
    .qunit.assertEquals[r`sym;enlist `EURUSD;"the crossed GBPUSD book and the USDJPY book with a negative level-0 size are withheld"]};

/ book_levels has no sym and folds a snapshot's levels into one book: it is mapped a plant batch (one `time`) at a time
.qt.qetl.normalizer_rebuild.test_book_levels_rebuilds_one_two_sided_book_per_snapshot:{[t]
    t0:.qt.qetl.normalizer_rebuild.t;
    bl:([] time:(4#t0+0D00:00:01),2#t0+0D00:00:02; ts:(4#t0),2#t0+0D00:00:01; instrument:6#`$"EUR/USD"; venue:6#`LPA; category:6#`FULL_AMOUNT;
        settle:6#`SP; side:`bid`ask`bid`ask`bid`ask; lvl:0 0 1 1 0 0; px:1.0999 1.1001 1.0998 1.1002 1.0997 1.1003; qty:1e6 1e6 2e6 2e6 1e6 1e6);
    r:.qetl.job.stream.normalizer.rows_with_time[`market_data;`book_levels;bl];
    .qunit.assertEquals[r`time;t0+0D00:00:01 0D00:00:02;"one book per snapshot, each with its batch's time"];
    .qunit.assertEquals[r`bid_prices;(1.0999 1.0998;enlist 1.0997);"two-sided, every level of the snapshot in it"];
    .qunit.assertEquals[r`ask_prices;(1.1001 1.1002;enlist 1.1003);"on both sides"];
    .qunit.assertFalse[.qetl.job.stream.normalizer.by_sym `book_levels;"and it is not read a sym at a time"]};

/ the rebuild workers keep a 1D grain: on UTC init refuses part of a day; off UTC the plan refuses the stack by name, before any window
.qt.qetl.normalizer_rebuild.test_the_rebuild_workers_refuse_an_off_grid_range_and_an_off_utc_stack:{[t]
    w:`hdb_executions_rebuild_backfill;
    f:{[w;a;b] .[.qetl.job.bounded.runtime.require_aligned;(w;.qetl.job.bounded.def w;a;b);{[e] e}]}[w];
    .qunit.assertEquals[f[2026.10.09D00:00;2026.10.10D00:00];2026.10.09D00:00 2026.10.10D00:00;"a UTC day passes init"];
    .qunit.assertTrue[(f[2026.10.09D10:13;2026.10.09D10:47]) like "*must be multiples of it*";"and part of one is refused"];
    saved:.qetl.io.calendar;
    `.qetl.io.calendar set "off=7200000000000,adj=0";
    r:@[.qpipe.job.hdb_executions_rebuild_backfill.plan;::;{x}];
    `.qetl.io.calendar set saved;
    .qunit.assertTrue[r like "*rolls off UTC midnight*";"off UTC the plan refuses, saying why"]};

/ a book_levels batch the mapping refuses (a negative quantity) is dropped, as live drops it: the other batches are rebuilt
.qt.qetl.normalizer_rebuild.test_a_book_levels_batch_the_mapping_refuses_is_dropped_alone:{[t]
    t0:.qt.qetl.normalizer_rebuild.t;
    bl:([] time:(2#t0+0D00:00:01),2#t0+0D00:00:02; ts:(2#t0),2#t0+0D00:00:01; instrument:4#`$"EUR/USD"; venue:4#`LPA; category:4#`FULL_AMOUNT;
        settle:4#`SP; side:`bid`ask`bid`ask; lvl:4#0; px:1.0999 1.1001 1.0997 1.1003; qty:1e6 1e6 1e6 -1e6);
    r:.qetl.job.stream.normalizer.rows_with_time[`market_data;`book_levels;bl];
    .qunit.assertEquals[r`time;enlist t0+0D00:00:01;"the good snapshot is rebuilt, the refused batch dropped"]};

/ market_data's bad_time is judged against the row's plant time (when live had it), not the clock at the rebuild
.qt.qetl.normalizer_rebuild.test_a_future_stamped_book_live_withheld_is_withheld_on_rebuild:{[t]
    t0:.qt.qetl.normalizer_rebuild.t;
    cb:([] time:t0+0D00:00:01 0D00:00:02; source_time:(t0+0D01;t0+0D00:00:01); venue:`binance`okx; sym:2#`BTCUSDT;
        bid_prices:(enlist 100f;enlist 100f); bid_sizes:(enlist 1f;enlist 1f); ask_prices:(enlist 101f;enlist 101f); ask_sizes:(enlist 1f;enlist 1f));
    r:.qetl.job.stream.normalizer.rows_with_time[`market_data;`crypto_book;cb];
    .qunit.assertEquals[r`venue;enlist `okx;"the book an hour ahead of its arrival is withheld, as live withheld it"]};

.qt.qetl.normalizer_rebuild.test_the_job_graph_shows_a_rebuild_reading_the_normalizer_s_sources:{[t]
    .qetl.dag.adopt_workers[];
    .qunit.assertEquals[asc (.qetl.dag.def `hdb_executions_rebuild_backfill)`inputs;`crypto_trades`orders`trades;"not its own output at the source, executions@hdb_executions_sources"];
    .qunit.assertTrue[`hdb_executions_rebuild_backfill in .qetl.dag.consumers `trades;"so lineage of trades reaches it"];
    .qunit.assertTrue[`hdb_market_data_rebuild_backfill in .qetl.dag.consumers `quote;"and of quote, the market_data rebuild"]};

/ The date is refused before anything is streamed while book_levels holds a usable book of a feed nobody declared; the rows are read only then,
/ not when every venue is declared, and a date with no book_levels partition is left to the rebuild's own refusal.
.qt.qetl.normalizer_rebuild.test_a_market_data_date_with_an_undeclared_feed_is_refused_by_name:{[t]
    `.qt.qetl.normalizer_rebuild.feed set `LPA;
    `.qetl.job.stream.normalizer.read set {[h;spec;a;b]
        `.qt.qetl.normalizer_rebuild.reads set .qt.qetl.normalizer_rebuild.reads,enlist spec`columns;
        t0:.qt.qetl.normalizer_rebuild.t;
        (spec`columns)#([] time:2#t0; ts:2#t0; instrument:2#`$"EUR/USD"; venue:2#.qt.qetl.normalizer_rebuild.feed; category:2#`FULL_AMOUNT; settle:2#`SP; side:`bid`ask; lvl:0 0; px:1.0999 1.1001; qty:1e6 1e6)};
    ask:{[u] .qpipe.source.hdb_market_data_sources.query[0i;.qt.qetl.normalizer_rebuild.from;.qt.qetl.normalizer_rebuild.to]};
    ok:.qpipe.source.hdb_market_data_sources.require_feeds_declared[0i;.qt.qetl.normalizer_rebuild.from;.qt.qetl.normalizer_rebuild.to];
    .qunit.assertEquals[(ok;.qt.qetl.normalizer_rebuild.reads);((::);enlist `time`venue);"every feed declared: only the venues are read"];
    `.qt.qetl.normalizer_rebuild.feed set `LP_NEW;
    .qunit.assertThrows[ask;::;"rebuild: book_levels holds books of LP_NEW, with no ladder kind declared in .qetl.venue.ladder_sources - 2026.10.09 would be covered without them*";"refused, naming the feed and the date"];
    .qunit.assertEquals[count .qetl.io.streams;0;"before a stream is opened"];
    `.qt.qetl.normalizer_rebuild.dates set enlist 2026.10.08;
    .qunit.assertThrows[ask;::;"*has no partition for 2026.10.09 in the HDB*";"a missing partition is the rebuild's own refusal"]};
