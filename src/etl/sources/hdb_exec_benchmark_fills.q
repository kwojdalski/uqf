/ hdb_exec_benchmark_fills.q - our fills to judge, the books to judge them against and the orders they came from, out of the local HDB (.qpipe.source.hdb_exec_benchmark_fills, #3067).
/ .
/ The live job (exec_benchmark_fills1) judges fills as they stream past, from buffers that die with their process. This is what its bounded twin reads
/ instead, four inputs from what the HDB holds:
/ .
/   `executions     the HDB's canonical executions, narrowed to what judging reads. The PRIMARY input: it owns the window and its rows are what a run counts
/   `market_data    the TOP OF BOOK of each fill's sym at the instants the benchmarks ask about - at the fill, at each horizon of the reversion after it, and
/                   at the instants of the parent of a fill whose parent is known - read where the partitions are memory-mapped (.qetl.mapped): memory stays
/                   proportional to the fills, never to the books. A supporting input: context, never cut to the window
/   `fill_orders    OPTIONAL. For each fill of the window that has one: the order it came from (placed_time, liquidity) and its parent order's id
/   `parent_orders  OPTIONAL. The parent orders those fills belong to: side, decision, start and end time, total quantity, limit
/ .
/ THE OPTIONAL INPUTS. Some flow has parent orders; most does not, and nothing in this tree writes them: `executions` carry no order. The HDB tables
/ `fill_orders` (fill_id, parent_id, placed_time, liquidity) and `parent_orders` (parent_id, sym, side, decision_time, start_time, end_time, total_qty,
/ limit_price) are read WHEN THE HDB HOLDS THEM, and an HDB that does not gives empty tables here - the window then is judged at fill level on what a fill is,
/ and no benchmark of a placement or a parent has a value, never a guess. The fixture below carries a few, so the levels are exercised.
/ .
/ The window is on the fill's source_time, the clock it is judged on, not the plant's `time` the HDB is partitioned by, so the query reads the dates the window maps to through the calendar in force, and a neighbor
/ partition only when its own range of the filter column reaches into the window (.qetl.io.partition_span, .qetl.io.hdb_dates): a lag of
/ either sign up to a day is found without being assumed, one beyond a day is missed, as the old blanket day missed it.
/ .
/ Live: export UQF_SOURCE_CRED_HDB_EXEC_BENCHMARK_FILLS=localhost:<hdb1's port> in the shell `uqs job backfill` runs from. Without it, the fixture below is used.

\d .

.qpipe.source.hdb_exec_benchmark_fills.source_name:`hdb_exec_benchmark_fills

/ The primary input: the HDB's executions, narrowed to what judging reads. fill_id is a string column.
.qpipe.source.hdb_exec_benchmark_fills.columns:`source_time`venue`sym`side`size`price`fill_id`clock
.qpipe.source.hdb_exec_benchmark_fills.types:"pssjffCs"

.qpipe.source.hdb_exec_benchmark_fills.time_column:`source_time

/ A fill is (venue; sym; fill_id): a venue numbers its fills per symbol (#3312); the worker writes by its own target_key.
.qpipe.source.hdb_exec_benchmark_fills.row_key:`venue`sym`fill_id

/ The shapes of the optional tables, and the supporting inputs: the books, and the two optional tables, read by the transform under these names.
.qpipe.source.hdb_exec_benchmark_fills.no_fill_orders:([] fill_id:(); parent_id:(); placed_time:`timestamp$(); liquidity:`symbol$())
.qpipe.source.hdb_exec_benchmark_fills.no_parent_orders:([] parent_id:(); sym:`symbol$(); side:`long$(); decision_time:`timestamp$(); start_time:`timestamp$(); end_time:`timestamp$(); total_qty:`float$(); limit_price:`float$())
.qpipe.source.hdb_exec_benchmark_fills.supporting:`market_data`fill_orders`parent_orders!(.qetl.plant.columns[`market_data;`source_time`sym`venue`bid`ask`clock];.qpipe.source.hdb_exec_benchmark_fills.no_fill_orders;.qpipe.source.hdb_exec_benchmark_fills.no_parent_orders)

/ .u.upd stamps `time` in UTC, and the sources' own stamps are UTC.
.qpipe.source.hdb_exec_benchmark_fills.tz:`UTC

/ The instants of the parents a window's fills belong to, as probes: each parent's decision, start and end, for its sym.
/ @param parents the parents
/ @return a table sym, time
/ @private
.qpipe.source.hdb_exec_benchmark_fills.parent_probes:{[parents]
    if[0=count parents; :0#([] sym:`symbol$(); time:`timestamp$())];
    raze {[parents;c] ([] sym:parents`sym; time:parents c)}[parents] each `decision_time`start_time`end_time}

/ The instants fills were placed, as probes: queue_drift and the cost of a placement read the book at placement, which no other probe need coincide with.
/ @param exe the fills
/ @param fo their orders
/ @param po the parents of those orders
/ @return a table sym, time
/ @private
.qpipe.source.hdb_exec_benchmark_fills.placement_probes:{[exe;fo;po]
    if[0=count fo; :0#([] sym:`symbol$(); time:`timestamp$())];
    i:.qpipe.transform.exec_benchmark.order_of[exe;fo;po];
    hit:where not null i;
    ([] sym:(exe`sym) hit; time:(fo`placed_time) i hit)}

/ The syms the target already holds a pretrade_cost value of in a window, read from the HDB process over IPC. A table never written holds none.
/ @param h a handle to the HDB
/ @param range_from inclusive lower bound, on trade_time
/ @param range_to exclusive upper bound
/ @return a symbol list
/ @eg .qpipe.source.hdb_exec_benchmark_fills.held_pretrade_syms[{`symbol$()};2026.09.17D00:00:00;2026.09.18D00:00:00]  ->  `symbol$()
.qpipe.source.hdb_exec_benchmark_fills.held_pretrade_syms:{[h;range_from;range_to]
    .qetl.source.ipc_span[h;{[a;b;span;prune]
        if[not `exec_benchmark in tables[]; :`symbol$()];
        ds:prune[`exec_benchmark;`trade_time;a;b;span];
        $[`date in cols exec_benchmark;
          / exec straight over a partitioned table is 'nyi on KDB-X: the select maps it, the exec runs on the result
          exec distinct sym from select sym from exec_benchmark where date in ds, feed=`fill, benchmark=`pretrade_cost, not null val, trade_time>=a, trade_time<b;
          exec distinct sym from exec_benchmark where feed=`fill, benchmark=`pretrade_cost, not null val, trade_time>=a, trade_time<b]};range_from;range_to]}

/ Refuse a window whose target holds pretrade_cost values of a sym this process does not declare a sigma and a volume for: pretrade_cost
/ has none without both (.qpipe.transform.exec_benchmark.declared), and the worker's `replace clears the whole window, so a run would delete
/ the values an earlier, fully declared run wrote and the window would be claimed covered (#3516).
/ @param h a handle to the HDB
/ @param range_from inclusive lower bound
/ @param range_to exclusive upper bound
/ @return the generic null when every sym held is declared
/ @throws error naming the syms held and not declared
.qpipe.source.hdb_exec_benchmark_fills.require_syms_declared:{[h;range_from;range_to]
    missing:.qpipe.source.hdb_exec_benchmark_fills.held_pretrade_syms[h;range_from;range_to] except (.qpipe.transform.exec_benchmark.declared[])`sym;
    if[count missing;
        '"hdb_exec_benchmark_fills: the target holds pretrade_cost of ",(", " sv string missing)," in the window, but no sigma and volume are declared for ",$[1=count missing;"it";"them"]," (.qpipe.transform.exec_benchmark.sigmas, volumes) - a replace would delete it: declare them, then run again"];
    }

/ Which of some fills the target holds a pretrade_cost value of in a window, read from the HDB process over IPC.
/ @param h a handle to the HDB
/ @param range_from inclusive lower bound, on trade_time
/ @param range_to exclusive upper bound
/ @param ids the fills' ids, strings
/ @return a table sym, venue, trade_id
/ @eg count .qpipe.source.hdb_exec_benchmark_fills.held_pretrade[{([] sym:`symbol$(); venue:`symbol$(); trade_id:())};2026.09.17D00:00:00;2026.09.18D00:00:00;enlist "f1"]  ->  0
.qpipe.source.hdb_exec_benchmark_fills.held_pretrade:{[h;range_from;range_to;ids]
    .qetl.source.ipc_span[h;{[ids;a;b;span;prune]
        if[not `exec_benchmark in tables[]; :([] sym:`symbol$(); venue:`symbol$(); trade_id:())];
        ds:prune[`exec_benchmark;`trade_time;a;b;span];
        r:$[`date in cols exec_benchmark;
          select sym, venue, trade_id from exec_benchmark where date in ds, feed=`fill, benchmark=`pretrade_cost, not null val, trade_time>=a, trade_time<b, trade_id in ids;
          select sym, venue, trade_id from exec_benchmark where feed=`fill, benchmark=`pretrade_cost, not null val, trade_time>=a, trade_time<b, trade_id in ids];
        flip {[c] $[(abs type c) within 20 76h; value c; c]} each flip r}[ids];range_from;range_to]}

/ Refuse a window whose target holds a pretrade_cost value of a fill that this process's snapshot store holds no fit for: the store is a status
/ directory's own, so an attachment's or another machine's holds none, or not the older one, and the worker's `replace would delete the
/ value. The fit asked for is the one the estimate would use (fit_of_fills). A fill with no placement time now has no value to make, fit or
/ not, and is not judged here.
/ @param h a handle to the HDB
/ @param range_from inclusive lower bound
/ @param range_to exclusive upper bound
/ @param exe the window's fills
/ @param fo their orders
/ @param po the parents of those orders
/ @return the generic null when every value held can be made again
/ @throws error naming the syms with no fit
.qpipe.source.hdb_exec_benchmark_fills.require_fits:{[h;range_from;range_to;exe;fo;po]
    p:.qpipe.transform.exec_benchmark.fills_of[exe;fo;po];
    t:p`t;
    w:where (not null t`placed_time) and null .qpipe.transform.exec_benchmark.fit_of_fills t;
    if[0=count w; :(::)];
    held:.qpipe.source.hdb_exec_benchmark_fills.held_pretrade[h;range_from;range_to;(p`ids) w];
    lost:distinct (t[`sym] w) where (flip ((t`sym) w;(t`venue) w;(p`ids) w)) in flip held`sym`venue`trade_id;
    if[count lost;
        '"hdb_exec_benchmark_fills: the target holds pretrade_cost of ",(", " sv string lost),", but this process's snapshot store holds no fit of ",$[1=count lost;"it";"them"]," ended when the order was placed - a replace would delete it: run where the fits are (UQF_STATUS_DIR), or fit the days before here"];
    }

/ The window's fills, the books they are judged against, and their orders and parents where the HDB has them.
/ @param h an open handle to the HDB
/ @param range_from inclusive lower bound
/ @param range_to exclusive upper bound
/ @return `executions`market_data`fill_orders`parent_orders!(...)
.qpipe.source.hdb_exec_benchmark_fills.query:{[h;range_from;range_to]
    .qpipe.source.hdb_exec_benchmark_fills.require_syms_declared[h;range_from;range_to];
    exe:.qetl.source.ipc_span[h;{[from_ts;to_ts;span;prune]
        ds:prune[`executions;`source_time;from_ts;to_ts;span];
        / the last delivery of a key wins, THEN the stamp orders them: sorting first made the latest-stamped win (#3537 ETL2-1)
        / a key's last delivery is found across the read, THEN the window keeps it or not: windowing first scored a
        / superseded delivery in the window it fell in while its correction was scored in the next
        / an id-less row has no identity, so each is kept as it is; an untimed redelivery replaces no timed one
        w:select source_time, venue, sym, side, size, price, fill_id, clock from `executions where date in ds, source_time>=from_ts, source_time<to_ts;
        k:0<count each w`fill_id;
        ids:distinct w[`fill_id] where k;
        r:0!select last source_time, last side, last size, last price, last clock by venue, sym, fill_id from `executions
            where date in ds, fill_id in ids, not null source_time;
        r:`source_time xasc ((`source_time`venue`sym`side`size`price`fill_id`clock)#r where (from_ts<=r`source_time)&r[`source_time]<to_ts),w where not k;
        flip {[c] $[(abs type c) within 20 76h; value c; c]} each flip r
      };range_from;range_to];
    / not a fill the live job would not keep
    exe:exe where .qpipe.transform.exec_benchmark.keep exe;
    nothing:`executions`market_data`fill_orders`parent_orders!(exe;.qpipe.source.hdb_exec_benchmark_fills.supporting`market_data;.qpipe.source.hdb_exec_benchmark_fills.no_fill_orders;.qpipe.source.hdb_exec_benchmark_fills.no_parent_orders);
    if[0=count exe; :nothing];
    fo:.qpipe.transform.exec_benchmark.read_fill_orders[h;range_from;range_to;exe`fill_id];
    po:.qpipe.transform.exec_benchmark.read_parent_orders[h;distinct (fo`parent_id) where 0<count each fo`parent_id];
    .qpipe.source.hdb_exec_benchmark_fills.require_fits[h;range_from;range_to;exe;fo;po];
    / the instants the benchmarks of a placement and of a parent read, as probes: a placement or a parent's start may be before the window, so the read reaches back to the earliest
    extra:.qpipe.source.hdb_exec_benchmark_fills.parent_probes[po],.qpipe.source.hdb_exec_benchmark_fills.placement_probes[exe;fo;po];
    earliest:min range_from,(extra`time) where not null extra`time;
    books:.qpipe.transform.exec_benchmark.books_at[h;exe`sym;exe`source_time;.qpipe.transform.exec_benchmark.steps[] except 0D;extra;earliest-.qpipe.transform.exec_benchmark.reach_before[]];
    `executions`market_data`fill_orders`parent_orders!(exe;books;fo;po)}

/ The longest a parent may work and still hold its fills' windows back for the book at its end: a parent open longer (a multi-day order, an
/ end_time of 0Wp) would freeze every window behind its first fill, so its windows are published and its end_mid left null.
.qpipe.source.hdb_exec_benchmark_fills.max_parent_hold:1D

/ How far the HDB holds what the window needs: the books' reach less the furthest horizon, no further than the newest fill, and not past
/ the first fill of a parent whose end_time the books have not reached - its end_mid reads the book there, and a window claimed complete
/ before that book landed lost it for good (hunt 1220 execbench #2). Only a parent that works within max_parent_hold holds a window back.
/ @param h an open handle to the HDB
/ @return the exclusive instant through which the fills and their books are present
/ @eg .qpipe.source.hdb_exec_benchmark_fills.complete_through[{2026.09.17D10:00:25}]  ->  2026.09.17D09:59:25.000000000
.qpipe.source.hdb_exec_benchmark_fills.complete_through:{[h]
    books:.qpipe.transform.exec_benchmark.books_through[h;`;last .qpipe.transform.exec_benchmark.steps[]];
    newest:.qetl.source.ipc_call[h;{[a] .qetl.mapped.newest_stamp[a;`source_time]};enlist `executions];
    if[(books<=-0Wp) or newest<=-0Wp; :-0Wp];
    books&newest&.qpipe.source.hdb_exec_benchmark_fills.first_open_parent_fill[h;books+last .qpipe.transform.exec_benchmark.steps[];.qpipe.source.hdb_exec_benchmark_fills.max_parent_hold]}

/ The earliest fill of a parent that ends after the newest book and works no longer than hold: a window holding it is not complete. A parent
/ is its last delivery (an amended end_time replaces the first). Read on the HDB; 0Wp when there is none, or the HDB holds no orders or parents.
/ @param h an open handle to the HDB
/ @param latest the newest book's stamp
/ @param hold the longest a parent may work and still hold a window back
/ @return a timestamp
/ @private
.qpipe.source.hdb_exec_benchmark_fills.first_open_parent_fill:{[h;latest;hold]
    .qetl.source.ipc_call[h;{[latest;hold]
        if[not all `parent_orders`fill_orders`executions in tables[]; :0Wp];
        ids:distinct exec parent_id from select parent_id from parent_orders where end_time>latest;
        if[0=count ids; :0Wp];
        ps:select parent_id, decision_time, start_time, end_time from parent_orders where parent_id in ids;
        ps:ps last each value group ps`parent_id;
        begun:?[null ps`start_time;ps`decision_time;ps`start_time];
        ps:ps where (ps[`end_time]>latest) and (ps[`end_time]<0Wp) and (not null begun) and (ps[`end_time]-begun)<=hold;
        if[0=count ps; :0Wp];
        / a parent's fills are not before it was decided or started: the partitions before that are not read. Those are the plant's days and
        / this is a UTC date, a day ahead of the plant's on a stack that rolls behind UTC; and one day more, as read_fill_orders reads
        d0:-2+`date$min (ps`decision_time),ps`start_time;
        fo:$[`date in cols fill_orders; select fill_id, parent_id from fill_orders where date>=d0, parent_id in ps`parent_id; select fill_id, parent_id from fill_orders where parent_id in ps`parent_id];
        if[0=count fo; :0Wp];
        / an order is its last delivery too: one moved off the parent since holds nothing back
        fo:$[`date in cols fill_orders; select fill_id, parent_id from fill_orders where date>=d0, fill_id in fo`fill_id; select fill_id, parent_id from fill_orders where fill_id in fo`fill_id];
        fo:fo last each value group fo`fill_id;
        fo:fo where (fo`parent_id) in ps`parent_id;
        if[0=count fo; :0Wp];
        m:$[`date in cols executions; select m:min source_time from executions where date>=d0, fill_id in fo`fill_id; select m:min source_time from executions where fill_id in fo`fill_id];
        t:first m`m;
        $[null t; 0Wp; t]};(latest;hold)]}

/ Can this window be judged, or are its books absent? A window that has fills and NO books at all is not ready, because every row it made would have no value.
/ @param batch the inputs as the query returns them
/ @param range_from inclusive lower bound
/ @param range_to exclusive upper bound
/ @return the unmet requirements, as a list of strings; () when ready
/ @eg .qpipe.source.hdb_exec_benchmark_fills.ready[.qpipe.source.hdb_exec_benchmark_fills.fixture[];2026.09.17D00:00;2026.09.18D00:00]  ->  ()
.qpipe.source.hdb_exec_benchmark_fills.ready:{[batch;range_from;range_to] / noqa: QF016 the hook's fixed signature
    $[(0<count batch`executions) and 0=count batch`market_data; enlist "the window has fills and no books to judge them against"; ()]}

/ Four buys of sym X on 2026.09.17: two on V1 that belong to the parent P1, one on V2 that carries an order but no parent, and one on the receipt
/ clock, which is not judged.
/ @return the fills, as the HDB's executions holds them
/ @eg count .qpipe.source.hdb_exec_benchmark_fills.raw_executions[]  ->  4
.qpipe.source.hdb_exec_benchmark_fills.raw_executions:{[]
    ([] source_time:2026.09.17D10:00:20 2026.09.17D10:00:30 2026.09.17D10:00:40 2026.09.17D10:00:41;
        venue:`V1`V1`V2`V1; sym:4#`X; side:1 1 1 1;
        size:2 1 3 1f; price:100.07 100.08 100.09 100.1;
        fill_id:("f1";"f2";"f3";"f4"); clock:`venue`venue`venue`receipt)}

/ The orders: f1 and f2 are children of the buy parent P1 (decided at 10:00:00, working from 10:00:10 to 10:00:50, 6 to do), f3 was placed at 10:00:30 and rested.
/ @return fill_orders
/ @eg count .qpipe.source.hdb_exec_benchmark_fills.raw_fill_orders[]  ->  3
.qpipe.source.hdb_exec_benchmark_fills.raw_fill_orders:{[]
    ([] fill_id:("f1";"f2";"f3"); parent_id:("P1";"P1";""); placed_time:2026.09.17D10:00:10 2026.09.17D10:00:10 2026.09.17D10:00:30; liquidity:`aggressive`aggressive`passive)}

/ The parent P1, a buy.
/ @return parent_orders
/ @eg count .qpipe.source.hdb_exec_benchmark_fills.raw_parent_orders[]  ->  1
.qpipe.source.hdb_exec_benchmark_fills.raw_parent_orders:{[]
    ([] parent_id:enlist "P1"; sym:enlist `X; side:enlist 1; decision_time:enlist 2026.09.17D10:00:00; start_time:enlist 2026.09.17D10:00:10; end_time:enlist 2026.09.17D10:00:50; total_qty:enlist 6f; limit_price:enlist 0n)}

/ The books: both venues quoting at 10:00:00, re-quoted within the age limit of every instant the first three fills and P1 read (10:00:00, 10:00:10, 10:00:50, and each
/ fill's own and horizons).
/ @return the books, as the HDB's market_data holds them
/ @eg count .qpipe.source.hdb_exec_benchmark_fills.raw_market_data[]  ->  20
.qpipe.source.hdb_exec_benchmark_fills.raw_market_data:{[]
    t:2026.09.17D10:00:00 2026.09.17D10:00:00 2026.09.17D10:00:10 2026.09.17D10:00:10 2026.09.17D10:00:19 2026.09.17D10:00:21 2026.09.17D10:00:29 2026.09.17D10:00:30 2026.09.17D10:00:30 2026.09.17D10:00:39 2026.09.17D10:00:40 2026.09.17D10:00:40 2026.09.17D10:00:46 2026.09.17D10:00:50 2026.09.17D10:00:50 2026.09.17D10:01:19 2026.09.17D10:01:20 2026.09.17D10:01:29 2026.09.17D10:01:30 2026.09.17D10:01:40;
    n:count t;
    mid:100f+(0.01*til n);
    src:n#`V1`V2;
    / the second venue's books a millisecond after the first's: two books of a sym stamped the same instant have no order, and "the latest book" would be either
    off:0D00:00:00.001*`long$src=`V2;
    ([] source_time:t+off; sym:n#`X; venue:src; bid:mid-0.01; ask:mid+0.01; clock:n#`venue)}

/ What query returns for the fixture's day.
/ @return `executions`market_data`fill_orders`parent_orders!(...)
/ @eg key .qpipe.source.hdb_exec_benchmark_fills.fixture[]  ->  `executions`market_data`fill_orders`parent_orders
.qpipe.source.hdb_exec_benchmark_fills.fixture:{[]
    `executions`market_data`fill_orders`parent_orders!(.qpipe.source.hdb_exec_benchmark_fills.raw_executions[];.qpipe.source.hdb_exec_benchmark_fills.raw_market_data[];.qpipe.source.hdb_exec_benchmark_fills.raw_fill_orders[];.qpipe.source.hdb_exec_benchmark_fills.raw_parent_orders[])}

.qetl.source.define[.qpipe.source.hdb_exec_benchmark_fills.source_name;
    `source`table_name`time_column`row_key`columns`types`query`fixture`tz`supporting`complete_through`ready!
    (.qpipe.source.hdb_exec_benchmark_fills.source_name;`executions;.qpipe.source.hdb_exec_benchmark_fills.time_column;.qpipe.source.hdb_exec_benchmark_fills.row_key;.qpipe.source.hdb_exec_benchmark_fills.columns;.qpipe.source.hdb_exec_benchmark_fills.types;.qpipe.source.hdb_exec_benchmark_fills.query;.qpipe.source.hdb_exec_benchmark_fills.fixture;.qpipe.source.hdb_exec_benchmark_fills.tz;.qpipe.source.hdb_exec_benchmark_fills.supporting;.qpipe.source.hdb_exec_benchmark_fills.complete_through;.qpipe.source.hdb_exec_benchmark_fills.ready)];

\d .
