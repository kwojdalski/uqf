/ test_posbook_restart.q - posbook after a restart marks as the running job does (#2460).
/ .
/ A running posbook marks a fill to the last mid it holds for the sym, however
/ old: the FX mark has no age limit. A restart replays the plant's log for the
/ current day alone, so a fill before its sym's first book of the day lost that
/ mid and was marked at its own price. The restarted job now seeds the history
/ from the HDB (posbook.q seed_mids, .qetl.mapped.last_tops), and these tests hold
/ the restarted job to the running one's answer.

/ The jobs this suite resets are process-global; leave the registry as found (#1375).
.qt.qpipe.job.posbook.beforeNamespace_save_jobs:{[] .qt.support.save_stream_jobs[`.qt.qpipe.job.posbook]}
.qt.qpipe.job.posbook.afterNamespace_restore_jobs:{[] .qt.support.restore_stream_jobs[`.qt.qpipe.job.posbook]}

/ The end of day D, and what was published by the job under test.
.qt.qpipe.job.posbook.d0:2026.10.09D23:59:00
.qt.qpipe.job.posbook.sent:()

.qt.qpipe.job.posbook.setUp_posbook:{[]
    .qetl.job.stream.reset `posbook;
    `.qt.qpipe.job.posbook.sent set ();
    .qetl.job.stream.wire[`posbook;{[t;x] .qt.qpipe.job.posbook.sent,:enlist (t;x); count x}];
    }
.qt.qpipe.job.posbook.tearDown_posbook:{[]
    .qetl.job.stream.reset `posbook;
    `.qetl.job.stream.replaying set 0b;
    `.qetl.job.stream.hdb_handle set {[] 0Ni};
    if[`market_data in key `.; ![`.;();0b;enlist `market_data]];
    }

/ A market_data batch of one FX book, as the plant delivers it.
.qt.qpipe.job.posbook.book:{[st;bid;ask]
    ([] time:enlist st; sym:enlist `EURUSD; market:enlist `fx; venue:enlist `lp; source_time:enlist st;
        bid_prices:enlist enlist bid; bid_sizes:enlist enlist 1e6; ask_prices:enlist enlist ask; ask_sizes:enlist enlist 1e6;
        clock:enlist `receipt; bid:enlist bid; ask:enlist ask)}

/ An executions batch of one buy of 1mm EURUSD at px.
.qt.qpipe.job.posbook.fill:{[st;px]
    ([] time:enlist st; source_time:enlist st; sym:enlist `EURUSD; venue:enlist `fx; side:enlist 1;
        size:enlist 1e6; price:enlist px; fee:enlist 0f; fee_ccy:enlist `; fill_id:enlist `$string st)}

/ The position rows published so far.
.qt.qpipe.job.posbook.positions:{[]
    raze {[p] p 1} each .qt.qpipe.job.posbook.sent where `position=first each .qt.qpipe.job.posbook.sent}

/ Stand `rows` in for the HDB's market_data, reached through a handle that runs in this process.
.qt.qpipe.job.posbook.stand_in_hdb:{[rows]
    `market_data set .qt.support.stand_in_market_data rows;
    `.qetl.job.stream.hdb_handle set {[] {value x}};
    }

/ Day D's last book as the HDB holds it: EURUSD 1.1000/1.1002 at 23:59:00, so mid 1.1001.
.qt.qpipe.job.posbook.hdb_rows:{[]
    ([] sym:`EURUSD`EURUSD`BTCUSD; venue:`lp`lp`bn; market:`fx`fx`crypto;
        source_time:2026.10.09D23:30:00 2026.10.09D23:59:00 2026.10.09D23:59:30;
        bid:1.0990 1.1000 61000f; ask:1.0992 1.1002 61002f; clock:3#`receipt;
        time:2026.10.09D23:30:00 2026.10.09D23:59:00 2026.10.09D23:59:30)}

/ The restart: the replay of D+1's log (the snapshot only, nothing marked yet),
/ the seed from the HDB the runner does after it, and the fill.
.qt.qpipe.job.posbook.restart_then:{[fill]
    .qetl.job.stream.reset `posbook;
    .qetl.job.stream.wire[`posbook;{[t;x] .qt.qpipe.job.posbook.sent,:enlist (t;x); count x}];
    `.qt.qpipe.job.posbook.sent set ();
    .qpipe.job.posbook.seed_mids 2026.10.10D00:00:00;
    .qpipe.job.posbook.on_batch[`executions;fill]}

.qt.qpipe.job.posbook.test_a_restarted_posbook_marks_a_fill_before_the_first_book_as_the_running_one_does:{[t]
    fill:.qt.qpipe.job.posbook.fill[2026.10.10D00:01:30;1.1050];
    .qpipe.job.posbook.on_batch[`market_data;.qt.qpipe.job.posbook.book[.qt.qpipe.job.posbook.d0;1.1000;1.1002]];
    .qpipe.job.posbook.on_batch[`executions;fill];
    running:.qt.qpipe.job.posbook.positions[];
    .qt.qpipe.job.posbook.stand_in_hdb .qt.qpipe.job.posbook.hdb_rows[];
    .qt.qpipe.job.posbook.restart_then fill;
    restarted:.qt.qpipe.job.posbook.positions[];
    .qunit.assertEquals[first running`mark_price;1.1001;"the running job marks to day D's last mid"];
    .qunit.assertEquals[restarted;running;"the restarted job publishes the same position row"];
    .qunit.assertEquals[first restarted`unrealized_pnl;-4900f;"1mm bought at 1.1050 against 1.1001"]};

.qt.qpipe.job.posbook.test_a_book_of_today_overrides_the_seed_as_it_does_in_the_running_job:{[t]
    .qt.qpipe.job.posbook.stand_in_hdb .qt.qpipe.job.posbook.hdb_rows[];
    .qetl.job.stream.reset `posbook;
    .qetl.job.stream.wire[`posbook;{[t;x] .qt.qpipe.job.posbook.sent,:enlist (t;x); count x}];
    `.qt.qpipe.job.posbook.sent set ();
    .qpipe.job.posbook.on_batch[`market_data;.qt.qpipe.job.posbook.book[2026.10.10D00:00:10;1.2000;1.2002]];
    .qpipe.job.posbook.seed_mids 2026.10.10D00:00:00;
    / before today's first book: the seed; at and after it: today's book
    .qpipe.job.posbook.on_batch[`executions;.qt.qpipe.job.posbook.fill[2026.10.10D00:00:05;1.15]];
    .qpipe.job.posbook.on_batch[`executions;.qt.qpipe.job.posbook.fill[2026.10.10D00:00:20;1.15]];
    .qunit.assertEquals[(.qt.qpipe.job.posbook.positions[])`mark_price;1.1001 1.2001;"the fill ahead of today's first book marks to the seed, the one after it to today's"]};

.qt.qpipe.job.posbook.test_only_the_fx_book_with_both_sides_is_seeded:{[t]
    .qt.qpipe.job.posbook.stand_in_hdb .qt.qpipe.job.posbook.hdb_rows[];
    n:.qpipe.job.posbook.seed_mids 2026.10.10D00:00:00;
    .qunit.assertEquals[n;1;"one sym seeded: the crypto top is not an own-book mid"];
    .qunit.assertEquals[.qpipe.job.posbook.mid_history[`rows]`sym;enlist `EURUSD;"only EURUSD is in the history"];
    .qunit.assertEquals[.qpipe.job.posbook.mid_history[`rows]`source_time;enlist 2026.10.09D23:59:00;"at the book's own time"]};

/ The mark of a fill at 00:01:30 on the new day, by the job that took in day D's `rows` and by one restarted with them in the HDB.
.qt.qpipe.job.posbook.running_and_restarted:{[rows]
    fill:.qt.qpipe.job.posbook.fill[2026.10.10D00:01:30;1.1050];
    .qetl.job.stream.reset `posbook;
    .qetl.job.stream.wire[`posbook;{[t;x] .qt.qpipe.job.posbook.sent,:enlist (t;x); count x}];
    `.qt.qpipe.job.posbook.sent set ();
    side:{[p] $[null p; `float$(); enlist p]};
    x:update bid_prices:side each bid, ask_prices:side each ask, rid:0N, two_sided_rid:0N from `time xasc rows;
    x:update bid_sizes:1f+0*bid_prices, ask_sizes:1f+0*ask_prices from x;
    .qpipe.job.posbook.on_batch[`market_data;(cols .qpipe.job.posbook.market_data)#x];
    .qpipe.job.posbook.on_batch[`executions;fill];
    a:first .qt.qpipe.job.posbook.positions[]`mark_price;
    .qt.qpipe.job.posbook.stand_in_hdb rows;
    .qt.qpipe.job.posbook.restart_then fill;
    a,first .qt.qpipe.job.posbook.positions[]`mark_price}

/ One day-D book per (minute before midnight; venue; bid; ask), received a second after its stamp, plus `lag`.
.qt.qpipe.job.posbook.day_rows:{[ago;venue;bid;ask;lag]
    st:2026.10.10D00:00:00-0D00:01*ago; n:count st;
    ([] time:st+0D00:00:01+lag; sym:n#`EURUSD; market:n#`fx; venue:venue; source_time:st; clock:n#`receipt; bid:bid; ask:ask)}

/ A venue that withdraws a side (or both) before the close leaves the running job the mid before it, and a restarted one must hold the same.
.qt.qpipe.job.posbook.test_the_seed_is_the_newest_two_sided_book_not_a_later_one_sided_one:{[t]
    f:.qt.qpipe.job.posbook.running_and_restarted; d:.qt.qpipe.job.posbook.day_rows;
    .qunit.assertEquals[f d[3 2 1;3#`lp;1.10 1.12 1.12;1.12 0n 0n;3#0D];1.11 1.11;"its offer withdrawn"];
    .qunit.assertEquals[f d[3 1;2#`lp;1.10 0n;1.12 0n;2#0D];1.11 1.11;"both sides withdrawn"];
    .qunit.assertEquals[f d[2000 1;2#`lp;1.10 1.10;1.12 0n;2#0D];1.11 1.11;"the two-sided book is in the partition before"];
    .qunit.assertEquals[f d[5 4 1;`lp`ox`lp;1.10 1.20 1.10;1.12 1.22 0n;3#0D];1.21 1.21;"another venue's newer two-sided book stands"]};

/ A day written before the pointer was stored answers by its latest book, and costs the other days nothing.
.qt.qpipe.job.posbook.test_a_partition_without_the_pointer_costs_only_its_own_answer:{[t]
    one:{[sym;st;ask] ([] sym:enlist sym; venue:enlist `lp; market:enlist `fx; source_time:enlist st; bid:enlist 1f; ask:enlist ask; clock:enlist `receipt; time:enlist st)};
    rows:raze (one[`EURUSD;2026.10.09D12:00;2f];one[`GBPUSD;2026.10.08D12:00;3f];one[`USDJPY;2026.10.08D11:00;4f];one[`USDJPY;2026.10.08D13:00;0n];one[`USDJPY;2026.10.07D13:00;5f]);
    real:.qetl.mapped.part;
    .qetl.mapped.part:{[real;sel;d] if[(d=2026.10.08) and `two_sided_rid in value sel; '"io"]; real[sel;d]}[real];
    `market_data set .qt.support.stand_in_market_data rows;
    r:@[{.qetl.mapped.last_tops x};`order`before`read_from`two_sided!(.qetl.mapped.market_order[];2026.10.10D0;2026.10.03D0;1b);{[e] `threw,`$e}];
    ![`.;();0b;enlist `market_data];
    .qetl.mapped.part:real;
    .qunit.assertEquals[exec sym!ask from r;`EURUSD`GBPUSD`USDJPY!2 3 5f;"the old day's two-sided book, and past its one-sided one the day before"]};

/ An HDB process not yet restarted after an upgrade answers in the old shape: the job says so and starts unseeded, it does not stop.
.qt.qpipe.job.posbook.test_an_hdb_process_of_an_older_version_leaves_the_job_unseeded:{[t]
    `.qetl.job.stream.hdb_handle set {[] {[q] ([] sym:enlist `EURUSD; venue:enlist `lp; market:enlist `fx; source_time:enlist 2026.10.09D23:59; bid:enlist 1.1; ask:enlist 1.2; clock:enlist `receipt)}};
    n:@[.qpipe.job.posbook.seed_mids;2026.10.10D00:00:00;{[e] `threw,`$e}];
    .qunit.assertEquals[n;0;"nothing seeded, nothing thrown"]};

/ Two venues' books of one source_time: the running job marks to the one it received last, whichever venue sorts last.
.qt.qpipe.job.posbook.test_the_seed_breaks_a_venue_tie_by_arrival:{[t]
    f:.qt.qpipe.job.posbook.running_and_restarted; d:.qt.qpipe.job.posbook.day_rows;
    .qunit.assertEquals[f d[1 1;`lp`ox;1.10 1.20;1.12 1.22;0D00:00:00.2 0D];1.11 1.11;"lp's came last"];
    .qunit.assertEquals[f d[1 1;`lp`ox;1.10 1.20;1.12 1.22;0D 0D00:00:00.2];1.21 1.21;"ox's came last"]};

.qt.qpipe.job.posbook.test_a_process_with_no_hdb_restarts_as_it_did:{[t]
    `.qetl.job.stream.hdb_handle set {[] 0Ni};
    n:.qpipe.job.posbook.seed_mids 2026.10.10D00:00:00;
    .qunit.assertEquals[n;0;"nothing to seed from"];
    .qpipe.job.posbook.on_batch[`executions;.qt.qpipe.job.posbook.fill[2026.10.10D00:01:30;1.1050]];
    .qunit.assertEquals[first (.qt.qpipe.job.posbook.positions[])`mark_price;1.105;"the fill-price fallback, as before the seed"]};

.qt.qpipe.job.posbook.test_the_declaration_seeds_after_the_replay:{[t]
    .qunit.assertEquals[.qetl.job.stream.def[`posbook][`on_replayed];.qpipe.job.posbook.on_replayed;"posbook's on_replayed is the seed"]};

/ --- the HDB side: .qetl.mapped.last_tops ---------------------------------

.qt.qpipe.job.posbook.test_last_tops_is_the_latest_book_of_each_sym_and_source_before_the_instant:{[t]
    rows:([] sym:`EURUSD`EURUSD`EURUSD`EURUSD`GBPUSD; venue:`lp`lp`lp`ox`lp; market:5#`fx;
        source_time:2026.10.08D10:00:00 2026.10.09D12:00:00 2026.10.10D00:00:05 2026.10.09D13:00:00 2026.10.07D09:00:00;
        bid:1 2 3 4 5f; ask:2 3 4 5 6f; clock:5#`receipt; time:5#2026.10.10D00:00:06);
    got:.qt.qpipe.job.posbook.last_tops[rows;2026.10.10D00:00:00;7D];
    .qunit.assertEquals[exec bid from `sym`venue xasc got;2 4 5f;"EURUSD ox 4, EURUSD lp 2 (the 00:00:05 book is after the instant), GBPUSD lp 5"]};

.qt.qpipe.job.posbook.last_tops:{[rows;before;lookback]
    `market_data set .qt.support.stand_in_market_data rows;
    r:@[{.qetl.mapped.last_tops x};`order`before`read_from!(.qetl.mapped.market_order[];before;before-lookback);{[e] `threw,e}];
    ![`.;();0b;enlist `market_data];
    if[`threw~first r; 'last r];
    r}

.qt.qpipe.job.posbook.test_one_infinitely_stamped_book_does_not_lose_the_good_books_of_its_batch:{[t]
    good:.qt.qpipe.job.posbook.book[.qt.qpipe.job.posbook.d0;1.1000;1.1002];
    bad:update sym:`GBPUSD, source_time:0Wp from good;
    .qpipe.job.posbook.on_batch[`market_data;good,bad];
    .qunit.assertEquals[distinct (.qetl.enrich.rows .qpipe.job.posbook.mid_history)`sym;enlist `EURUSD;"EURUSD's mid is kept, the 0Wp book dropped"]};
