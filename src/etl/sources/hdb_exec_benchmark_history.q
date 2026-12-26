/ hdb_exec_benchmark_history.q - the fills' history the pre-trade cost model is fitted on, out of the local HDB (.qpipe.source.hdb_exec_benchmark_history, #3067).
/ .
/ hdb_exec_benchmark_fit_backfill fits pretrade_cost (.qf.exec.bench_pretrade_cost_fit) once a day on a trailing history of our own fills. This source reads it:
/   `executions        the window's day - the day the fit is made at the end of
/   `history_before    the fills of the days before it, as many as the history is long (.qpipe.source.hdb_exec_benchmark_history.days, less the window's own)
/   `fill_orders       the orders of all of those fills the HDB holds (OPTIONAL: see hdb_exec_benchmark_fills): the placement time a fit needs
/   `market_data       the book at each placement, as the latest book of each venue at or before the instant, read where the partitions are memory-mapped
/                      (.qetl.mapped): only the matched books come back, never a day of them
/   `declared          the sigma and the volume declared for each sym in THIS process (.qpipe.transform.exec_benchmark.declared), not the HDB's: the
/                      model's other inputs, read with the history so a fit is a function of what the source returned and the fixture can carry them
/ A flow whose HDB holds no `fill_orders` has no fill with a placement time, so the fit has nothing to fit on and publishes no row: a fit made with no
/ placement would be a model of something else.
/ .
/ COMPLETE THROUGH the newest fill the HDB holds, for the reason hdb_exec_benchmark_fills' header gives.
/ .
/ Live: export UQF_SOURCE_CRED_HDB_EXEC_BENCHMARK_HISTORY=localhost:<hdb1's port> in the shell `uqs job backfill` runs from. Without it, the fixture is used.

\d .

.qpipe.source.hdb_exec_benchmark_history.source_name:`hdb_exec_benchmark_history

/ The fills' columns a fit reads.
.qpipe.source.hdb_exec_benchmark_history.columns:`source_time`venue`sym`side`size`price`fill_id`clock
.qpipe.source.hdb_exec_benchmark_history.types:"pssjffCs"

.qpipe.source.hdb_exec_benchmark_history.time_column:`source_time

.qpipe.source.hdb_exec_benchmark_history.row_key:`venue`sym`fill_id

/ How many days a fit's history spans, the window's day included.
.qpipe.source.hdb_exec_benchmark_history.days:3

/ The supporting inputs: the days before the window, the orders of the fills, the books at their placement, and the declarations.
.qpipe.source.hdb_exec_benchmark_history.supporting:`history_before`fill_orders`market_data`declared!(.qetl.plant.columns[`executions;.qpipe.source.hdb_exec_benchmark_history.columns];([] fill_id:(); parent_id:(); placed_time:`timestamp$(); liquidity:`symbol$());.qetl.plant.columns[`market_data;`source_time`sym`venue`bid`ask`clock];([] sym:`symbol$(); sigma:`float$(); volume:`float$()))

.qpipe.source.hdb_exec_benchmark_history.tz:`UTC

/ The fills of [from_ts; to_ts) on the venue's clock, with enumerated symbols decoded on the HDB.
/ What runs on the HDB: `query` sends it through .qetl.source.ipc, once for the window's day and once for the days before it.
/ @param from_ts inclusive lower bound
/ @param to_ts exclusive upper bound
/ @return the fills in the order the HDB holds them (delivery order): last_deliveries reads that order, then sorts by source_time
/ @private
.qpipe.source.hdb_exec_benchmark_history.rows:{[from_ts;to_ts;span;prune]
    ds:prune[`executions;`source_time;from_ts;to_ts;span];
    r:select source_time, venue, sym, side, size, price, fill_id, clock from `executions
        where date in ds, source_time>=from_ts, source_time<to_ts, clock=`venue;
    flip {[c] $[(abs type c) within 20 76h; value c; c]} each flip r}

/ The fills of the days before and of the window's day, each fill once: the LAST delivery of an identity stays, wherever it sits, as the
/ fills twin judges it (#3537), so the model is not fitted on the price a correction replaced (hunt 1220 execbench #8). An id-less row is kept.
/ @param before the fills of the days before the window, in delivery order
/ @param day the window's fills, in delivery order
/ @return (before; day), without the superseded deliveries, each by source_time
/ @private
.qpipe.source.hdb_exec_benchmark_history.last_deliveries:{[before;day]
    all_:before,day;
    keep:reverse not .qf.port.redelivered[reverse all_;.qf.port.fill_identity];
    n:count before;
    (`source_time xasc before where n#keep;`source_time xasc day where n _ keep)}

/ The window's day, the days before it, the orders of all of them, the books at their placements, and this process's declarations.
/ @param h an open handle to the HDB
/ @param range_from inclusive lower bound
/ @param range_to exclusive upper bound
/ @return `executions`history_before`fill_orders`market_data`declared!(...)
.qpipe.source.hdb_exec_benchmark_history.query:{[h;range_from;range_to]
    back:(.qpipe.source.hdb_exec_benchmark_history.days-1)*1D;
    day:.qetl.source.ipc_span[h;.qpipe.source.hdb_exec_benchmark_history.rows;range_from;range_to];
    before:.qetl.source.ipc_span[h;.qpipe.source.hdb_exec_benchmark_history.rows;range_from-back;range_from];
    / a fill is one (venue; sym; fill_id), however often it was delivered: its last delivery stands, as the fills twin judges it
    d:.qpipe.source.hdb_exec_benchmark_history.last_deliveries[before;day];
    before:d 0; day:d 1;
    both:day,before;
    declared:.qpipe.transform.exec_benchmark.declared[];
    none:`executions`history_before`fill_orders`market_data`declared!(day;before;.qpipe.source.hdb_exec_benchmark_history.supporting`fill_orders;.qpipe.source.hdb_exec_benchmark_history.supporting`market_data;declared);
    if[0=count both; :none];
    fo:.qpipe.transform.exec_benchmark.read_fill_orders[h;range_from-back;range_to;both`fill_id];
    if[0=count fo; :none];
    / the order the fit judges each fill by: the transform's own rule, with the parents it is given (none)
    i:.qpipe.transform.exec_benchmark.order_of[both;fo;0#.qpipe.transform.exec_benchmark.parent_orders_in];
    found:?[null i;0Np;(fo`placed_time) 0^i];
    placed:where not null found;
    probes:distinct ([] sym:(both`sym) placed; time:found placed);
    books:.qpipe.transform.exec_benchmark.books_at[h;probes`sym;probes`time;`timespan$();0#([] sym:`symbol$(); time:`timestamp$());(range_from-back)-.qpipe.transform.exec_benchmark.reach_before[]];
    `executions`history_before`fill_orders`market_data`declared!(day;before;fo;books;declared)}

/ The instant through which the HDB holds the fills: its newest fill's source stamp, -0Wp when it holds none.
/ @param h an open handle to the HDB
/ @return the exclusive instant through which the fills are present
/ @eg .qpipe.source.hdb_exec_benchmark_history.complete_through[{2026.09.17D10:00:25}]  ->  2026.09.17D10:00:25.000000000
.qpipe.source.hdb_exec_benchmark_history.complete_through:{[h]
    .qetl.source.ipc_call[h;{[a] .qetl.mapped.newest_stamp[a;`source_time]};enlist `executions]}

/ Can this window be fitted? The declarations are this process's, not the HDB's (.qpipe.transform.exec_benchmark.sigmas and .volumes): a process
/ that declares none fits nothing, and a `replace of the day would then delete the fits an earlier run stored. A window with fills and no
/ declaration at all is therefore not ready - nothing is published or claimed (#3264). A window with no fills is ready: there is nothing to fit.
/ @param batch the query's dictionary
/ @param range_from inclusive lower bound
/ @param range_to exclusive upper bound
/ @return the unmet requirements, as a list of strings; () when ready
/ @eg .qpipe.source.hdb_exec_benchmark_history.ready[.qpipe.source.hdb_exec_benchmark_history.fixture[];2026.09.17D00:00:00;2026.09.18D00:00:00]  ->  ()
.qpipe.source.hdb_exec_benchmark_history.ready:{[batch;range_from;range_to] / noqa: QF016 the hook's fixed signature
    if[0=count batch`executions; :()];
    $[0=count batch`declared;
      enlist "no sym has both a sigma and a volume declared in this process (.qpipe.transform.exec_benchmark.sigmas and .volumes): load the declarations the fits are made with, then run again";
      ()]}

/ A fittable history on sym X, venue V1: a buy or a sell every ten seconds for 3000 seconds ending at the window's midnight (the day before) and 3000
/ more from it (the window's day), each placed three seconds before its fill, at a price that walks a seeded wiggle from the mid. Deterministic, so a fit on it is.
/ @param start the first fill's time
/ @return a table of fills and the table of their orders
/ @private
.qpipe.source.hdb_exec_benchmark_history.day:{[start]
    n:300;
    i:til n;
    t:start+(10000000000*i);
    s:n#1 -1 1 1 -1 -1 1 -1;
    wiggle:0.0002*sin 2.3*i;
    wobble:0.5*sin 0.4*i;
    scale:1f+wobble;
    spread:0.01*scale;
    swing:0.5*cos 1.1*i;
    size:1f+swing;
    impact:0.003*sqrt size;
    paid:(0.5*spread)+impact;
    price:100f+wiggle+(s*paid);
    ([] source_time:t; venue:n#`V1; sym:n#`X; side:s; size:size; price:price; fill_id:{"hf",string x} each `long$(t-2026.09.16D00:00:00)%1000000000; clock:n#`venue)}

/ The orders of a day's fills: placed three seconds before.
/ @param day_fills a day's fills
/ @return fill_orders
/ @private
.qpipe.source.hdb_exec_benchmark_history.orders:{[day_fills]
    ([] fill_id:day_fills`fill_id; parent_id:(count day_fills)#enlist ""; placed_time:(day_fills`source_time)-0D00:00:03; liquidity:(count day_fills)#`aggressive)}

/ The books at the placements: a book every second with a spread that varies and a mid that drifts, so the cost has a spread and an impact feature that move apart.
/ @param start the day's start
/ @return market_data rows
/ @private
.qpipe.source.hdb_exec_benchmark_history.books:{[start]
    n:3200;
    i:til n;
    t:(start-0D00:00:10)+(1000000000*i);
    mid:100f+(0.002*sin 0.05*i);
    wobble:0.5*sin 0.4*i;
    scale:1f+wobble;
    half:0.005*scale;
    ([] source_time:t; sym:n#`X; venue:n#`V1; bid:mid-half; ask:mid+half; clock:n#`venue)}

/ What query returns for the fixture: the window's day (2026.09.17), the day before, their orders and books, and a sigma and a volume declared for X.
/ @return `executions`history_before`fill_orders`market_data`declared!(...)
/ @eg key .qpipe.source.hdb_exec_benchmark_history.fixture[]  ->  `executions`history_before`fill_orders`market_data`declared
.qpipe.source.hdb_exec_benchmark_history.fixture:{[]
    d:.qpipe.source.hdb_exec_benchmark_history.day 2026.09.17D00:00:00;
    b:.qpipe.source.hdb_exec_benchmark_history.day 2026.09.16D00:00:00;
    books:.qpipe.source.hdb_exec_benchmark_history.books 2026.09.16D00:00:00;
    declared:([] sym:enlist `X; sigma:enlist 0.002; volume:enlist 1000f);
    `executions`history_before`fill_orders`market_data`declared!(d;b;(.qpipe.source.hdb_exec_benchmark_history.orders b),.qpipe.source.hdb_exec_benchmark_history.orders d;books,.qpipe.source.hdb_exec_benchmark_history.books 2026.09.17D00:00:00;declared)}

.qetl.source.define[.qpipe.source.hdb_exec_benchmark_history.source_name;
    `source`table_name`time_column`row_key`columns`types`query`fixture`tz`supporting`complete_through`ready`read_margin!
    (.qpipe.source.hdb_exec_benchmark_history.source_name;`executions;.qpipe.source.hdb_exec_benchmark_history.time_column;.qpipe.source.hdb_exec_benchmark_history.row_key;.qpipe.source.hdb_exec_benchmark_history.columns;.qpipe.source.hdb_exec_benchmark_history.types;.qpipe.source.hdb_exec_benchmark_history.query;.qpipe.source.hdb_exec_benchmark_history.fixture;.qpipe.source.hdb_exec_benchmark_history.tz;.qpipe.source.hdb_exec_benchmark_history.supporting;.qpipe.source.hdb_exec_benchmark_history.complete_through;.qpipe.source.hdb_exec_benchmark_history.ready;{[] (((.qpipe.source.hdb_exec_benchmark_history.days-1)*1D)+.qpipe.transform.exec_benchmark.reach_before[])})];

\d .
