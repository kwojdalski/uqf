/ exec_benchmark.q - the one computation of the execution benchmark rows (.qpipe.transform.exec_benchmark, #3067).
/ .
/ The live jobs (src/etl/streaming/exec_benchmark_trades.q and exec_benchmark_fills.q) and their bounded twins (src/etl/workers/) call the
/ SAME two functions, `trade_rows` and `fill_rows`, so a trade the stack judged and the same trade re-judged from the HDB are one set of rows.
/ This file does no benchmark arithmetic: it puts what the plant carries into the library's vocabulary (.qf.exec.bench_inputs), picks the
/ benchmarks, and computes every value through .qf.exec.bench_measure - the registry's one dispatcher - and records the row's level and the level it
/ was judged at.
/ .
/ WHAT IS PUBLISHED. One row per (feed; venue; sym; trade_id; benchmark): `val` in the unit the registry declares (.qf.exec.bench_measures), a
/ cost positive when it went against the trader. A benchmark a trade cannot support has NO row: a missing row is "no support", and nothing
/ is published as a null. `level` is what the row is (market, fill, or parent), `judged` the level the benchmark was judged at.
/ .
/ THE BENCHMARK SET is declared, not discovered per run, and is one the jobs can honour. The jobs read ONE reference table, the top of the books
/ (a horizon job's second input), so the set is the registry's benchmarks that read nothing else - the book at the trade, the book after it
/ (the reversion), the book at a parent's instants:
/   trade feed   mid_at_trade, spread_capture, best_venue, consolidated_mid, reversion           (level market)
/   fill feed    the same, queue_drift and pretrade_cost (fill level: a fill carrying the time its order was placed), and a parent's
/                arrival_mid, decision_price, arrival_far, arrival_near, end_mid and delay_cost (parent level: a fill whose parent is known)
/ The rest of the 30 read the public tape (prev_trade, peer_flow, the session and bucket VWAPs, the interval VWAP, median and participation
/ price), a session's open or a fixing, the stream of mids over a parent's interval (interval_twap), or all of a parent's fills (the shortfall
/ and its parts, the impact, the missed fill, the trajectory gap): a job that judges a trade against ONE reference table cannot hold a second,
/ and a parent's fills arrive in batches, so a value that reads them would change with how they were grouped. They are computed on demand
/ through the dispatcher, on a t that holds what they read. docs/guides/execution-benchmarks.md has the table, held to the registry by a test.
/ .
/ WHAT A FILL KNOWS. The plant's `executions` carry no order: a fill's placement time, liquidity flag and parent order live in two optional
/ tables - `fill_orders` and `parent_orders` - that some flow has and most does not. A fill that is in them is judged at the level they
/ carry; a fill that is not is judged at fill level on what it is (a market benchmark of it, and no placement or parent benchmark). The live
/ job has no feed of either, so it judges at market on every fill; the twin reads them from the HDB when the HDB holds them (the
/ source's `supporting` input) and a window of a flow without them is the live job's window row for row.
/ .
/ THE FITTED MODEL. pretrade_cost is a model fitted on our own fills (.qf.exec.bench_pretrade_cost_fit). The daily fit job
/ (hdb_exec_benchmark_fit_backfill) stores the coefficients as a write-once snapshot of kind `exec_cost_model` (.qetl.snapshot), one per sym,
/ and `fit_for` picks, per fill, the one with the NEWEST fit end at or before the fill's own time - by the fit's end, never by the order
/ the snapshots were stored in, and never one fitted on fills after this one. The row's `model_id` names the snapshot, so a value is tied to
/ the coefficients that made it. It also needs a declared sigma and a declared volume for the sym, as the library takes neither from nowhere:
/ until they are declared (`sigmas`, `volumes`) nothing is published, never a default standing in.
/ .
/ Part of the execution benchmark job family, and removed with it (tests/qrun/test_exec_benchmark_removal.py).

\d .

/ The clock a benchmark is judged on: the venue's own stamp, on both the trade and the book. A row on another clock is not judged.
.qpipe.transform.exec_benchmark.clock:`venue

/ The benchmarks each feed publishes (see the header): the registry's names.
.qpipe.transform.exec_benchmark.book_names:`mid_at_trade`spread_capture`best_venue`consolidated_mid`reversion
.qpipe.transform.exec_benchmark.fill_extra:`queue_drift`pretrade_cost`arrival_mid`decision_price`arrival_far`arrival_near`end_mid`delay_cost
.qpipe.transform.exec_benchmark.names:`trade`fill!(.qpipe.transform.exec_benchmark.book_names;.qpipe.transform.exec_benchmark.book_names,.qpipe.transform.exec_benchmark.fill_extra)

/ The declarations pretrade_cost needs and nothing supplies: sym -> the volatility over the cost's horizon (a fraction), sym -> the volume the
/ fill's share is taken of. Declared by whoever deploys the job; a sym without both has no pretrade_cost.
.qpipe.transform.exec_benchmark.sigmas:(`symbol$())!`float$()
.qpipe.transform.exec_benchmark.volumes:(`symbol$())!`float$()

/ The syms declared with both a sigma and a volume, and those two: what the fit's source (hdb_exec_benchmark_history) reads of this process.
/ @return sym, sigma, volume; one row per sym with both, by sym
/ @eg count .qpipe.transform.exec_benchmark.declared[]  ->  0
.qpipe.transform.exec_benchmark.declared:{[]
    s:asc (key .qpipe.transform.exec_benchmark.sigmas) inter key .qpipe.transform.exec_benchmark.volumes;
    ([] sym:`symbol$s; sigma:`float$.qpipe.transform.exec_benchmark.sigmas s; volume:`float$.qpipe.transform.exec_benchmark.volumes s)}

/ The snapshot kind of a fitted pre-trade cost model, and how long a read of the snapshot store is trusted for.
.qpipe.transform.exec_benchmark.model_kind:`exec_cost_model
.qpipe.transform.exec_benchmark.cache_for:0D00:05

/ The least a job waits before judging, however early its horizons are.
.qpipe.transform.exec_benchmark.settle:0D00:00:01

/ How late a trade may arrive and still find its books, how long a judged trade is remembered, how long a job waits for a trade's books before
/ giving up on it beyond the horizon, and the grid the job checks readiness on.
.qpipe.transform.exec_benchmark.lateness:0D00:00:30
.qpipe.transform.exec_benchmark.remember:0D01
.qpipe.transform.exec_benchmark.grace:0D00:05
.qpipe.transform.exec_benchmark.period:0D00:00:01

/ The table's columns a job reads of each input, and the optional inputs' shapes.
.qpipe.transform.exec_benchmark.trades_in:.qetl.plant.columns[`crypto_public_trades;`source_time`venue`sym`side`price`size`trade_id]
.qpipe.transform.exec_benchmark.fills_in:.qetl.plant.columns[`executions;`source_time`venue`sym`side`size`price`fill_id`clock]
.qpipe.transform.exec_benchmark.books_in:.qetl.plant.columns[`market_data;`source_time`sym`venue`bid`ask`clock]
.qpipe.transform.exec_benchmark.fill_orders_in:([] fill_id:(); parent_id:(); placed_time:`timestamp$(); liquidity:`symbol$())
.qpipe.transform.exec_benchmark.parent_orders_in:([] parent_id:(); sym:`symbol$(); side:`long$(); decision_time:`timestamp$(); start_time:`timestamp$(); end_time:`timestamp$(); total_qty:`float$(); limit_price:`float$())

/ The shape of a result: the published columns of exec_benchmark.
/ @return an empty table
/ @private
.qpipe.transform.exec_benchmark.empty:{[] 0#.qetl.plant.published `exec_benchmark}

/ How long a trade waits before it is judged: the furthest horizon of the reversion, and a settling second.
/ @return a timespan
/ @eg .qpipe.transform.exec_benchmark.horizon[]  ->  0D00:01:01
.qpipe.transform.exec_benchmark.horizon:{[]
    d:(.qf.exec.bench_measures `reversion)`defaults;
    (max d`horizons)+.qpipe.transform.exec_benchmark.settle}

/ How far BEFORE a trade a book is read: the age a book may have and still count.
/ @return a timespan
/ @eg .qpipe.transform.exec_benchmark.reach_before[]  ->  0D00:00:05
.qpipe.transform.exec_benchmark.reach_before:{[] .qf.mkt.reference_max_age}

/ The instants after a trade a benchmark reads the book at: none, and each horizon of the reversion.
/ @return timespans, the first zero
/ @eg .qpipe.transform.exec_benchmark.steps[]  ->  0D 0D00:00:01 0D00:00:10 0D00:01:00
.qpipe.transform.exec_benchmark.steps:{[] (enlist 0D),(.qf.exec.bench_measures `reversion)[`defaults][`horizons]}

/ ------------------------------------------------------------------ the inputs, in the library's vocabulary

/ The books in the library's vocabulary: one row per book on the venue's clock with both sides quoted, by time and then venue. The sizes are not read (the
/ flat top of book carries none), so a benchmark that weights by them has no value and is not in the set. Books of one source_time are put in
/ venue order, not left in arrival order: the as-of reads the last of them, and the live job and its HDB twin, fed the same books in a different
/ order, judged a trade against different books (#3263).
/ @param books market_data rows: source_time, sym, venue, bid, ask, clock
/ @return time, sym, venue, mid, bid, ask, bid_size, ask_size
/ @eg count .qpipe.transform.exec_benchmark.book_of 0#.qpipe.transform.exec_benchmark.books_in  ->  0
.qpipe.transform.exec_benchmark.book_of:{[books]
    / keep's rule, so a side of 0w is no price here either (it published an infinite mid, hunt 1220 execbench #1)
    r:`source_time`venue xasc books where (not null books`source_time) and .qpipe.transform.exec_benchmark.keep books;
    n:count r;
    both:(r`bid)+r`ask;
    ([] time:r`source_time; sym:r`sym; venue:r`venue; mid:0.5*both; bid:r`bid; ask:r`ask; bid_size:n#0n; ask_size:n#0n)}

/ The public prints a job judges, in the library's vocabulary: those with a venue stamp, an aggressor and a usable price and size
/ (.qf.mkt.level_ok). A print whose aggressor the venue did not report is not judged - a cost has no sign without one - nor one at a price
/ of 0 or 0w, which would publish an infinite or -10000 bps benchmark.
/ @param trades crypto_public_trades rows
/ @return a dictionary of ids (the trade_id of each, strings) and t (the trades)
/ @eg count (.qpipe.transform.exec_benchmark.trades_of 0#.qpipe.transform.exec_benchmark.trades_in)`t  ->  0
.qpipe.transform.exec_benchmark.trades_of:{[trades]
    r:select from trades where not null source_time, side in 1 -1, .qf.mkt.level_ok["f"$price;"f"$size];
    t:([] time:r`source_time; sym:r`sym; venue:r`venue; price:r`price; size:r`size; side:r`side; level:(count r)#`market);
    `ids`t!(r`trade_id;t)}

/ The order of each fill: the row of fill_orders judged and probed for it. ONE rule for the transform and both sources, or the book a
/ placement is judged at is not among those read. An order delivered again (a corrected placed_time) is its last delivery. fill_orders names a
/ fill by fill_id alone, which venues and syms may reuse: an order whose parent is of another sym is not the fill's own.
/ @param exe fills: fill_id and sym are read
/ @param fill_orders the orders, in delivery order; empty for none
/ @param parent_orders the parents known, in delivery order; empty for none
/ @return a long per fill, a row of fill_orders, null for none
/ @eg .qpipe.transform.exec_benchmark.order_of[([] fill_id:("f1";"f2"); sym:`X`X);([] fill_id:("f1";"f1"); parent_id:("";""));0#.qpipe.transform.exec_benchmark.parent_orders_in]  ->  1 0N
.qpipe.transform.exec_benchmark.order_of:{[exe;fill_orders;parent_orders]
    if[0=count fill_orders; :(count exe)#0N];
    / reversed, a find gives the last delivery; matched as strings, never cast to symbols: a fill id is unique, and each one interned would
    / grow the symbol pool for good (#3010, #3264)
    last_of:{[ks;vals;query] .qf.exec.bench_lookup[reverse ks;reverse vals;query]};
    of:last_of[parent_orders`parent_id;parent_orders`sym;fill_orders`parent_id];
    of:?[0<count each fill_orders`parent_id;of;`];
    at:{[last_of;fill_orders;ix;ids] last_of[(fill_orders`fill_id) ix;ix;ids]}[last_of;fill_orders];
    out:at[where null of;exe`fill_id];
    own:{[at;of;exe;out;s] w:where s=exe`sym; @[out;w;|;at[where of=s;(exe`fill_id) w]]}[at;of;exe];
    own/[out;(distinct of where not null of) inter exe`sym]}

/ The fills a job judges, in the library's vocabulary: those on the venue's clock with a side and a usable price and size
/ (.qf.mkt.level_ok), at the level the optional tables give them.
/ @param exe executions rows
/ @param fill_orders optional: fill_id, parent_id, placed_time, liquidity
/ @param parent_orders optional: parent_id and the parent's side, instants, quantity and limit
/ @return a dictionary of ids (the fill_id of each, strings), t (the fills: level fill, or parent where the parent is known; parent_id a string, empty where none is known) and parents (the table m takes, parent_id a string, empty when none is known)
/ @eg count (.qpipe.transform.exec_benchmark.fills_of[0#.qpipe.transform.exec_benchmark.fills_in;0#.qpipe.transform.exec_benchmark.fill_orders_in;0#.qpipe.transform.exec_benchmark.parent_orders_in])`t  ->  0
.qpipe.transform.exec_benchmark.fills_of:{[exe;fill_orders;parent_orders]
    r:select from exe where not null source_time, side in 1 -1, clock=.qpipe.transform.exec_benchmark.clock, .qf.mkt.level_ok["f"$price;"f"$size];
    n:count r;
    i:.qpipe.transform.exec_benchmark.order_of[r;fill_orders;parent_orders];
    has:where not null i;
    placed:@[n#0Np;has;:;(fill_orders`placed_time) i has];
    liquidity:@[n#`;has;:;(fill_orders`liquidity) i has];
    / a parent delivered again (amended) is its last delivery: the parents' join refused two rows of one parent_id for the whole window
    / (hunt 1220 execbench #3). A parent id is a string, never interned: one per parent grew the pool for the life of a backfill process (#3430)
    parent_orders:parent_orders `long$last each value group parent_orders`parent_id;
    pid:@[n#enlist "";has;:;(fill_orders`parent_id) i has];
    pk:parent_orders`parent_id;
    known:$[n; (0<count each pid) and pid in pk; 0#0b];
    / a fill on the other side from its parent is not that parent's child: judged as a fill, where the library refuses the whole window
    known:known and (r`side)=.qf.exec.bench_lookup[pk;parent_orders`side;pid];
    parents:([] parent_id:pk; side:parent_orders`side; decision_time:parent_orders`decision_time; start_time:parent_orders`start_time; end_time:parent_orders`end_time; total_qty:parent_orders`total_qty; limit_price:parent_orders`limit_price);
    t:([] time:r`source_time; sym:r`sym; venue:r`venue; price:r`price; size:r`size; side:r`side; level:?[known;`parent;`fill]; placed_time:placed; liquidity:liquidity; parent_id:@[pid;w;:;(count w:where not known)#enlist ""]);
    `ids`t`parents!(r`fill_id;t;distinct parents)}

/ Each row's parent id as a string, empty where it has none: fills_of carries them as strings, never symbols (#3430); a t
/ built by hand in the library's vocabulary may carry symbols.
/ @param t the trades
/ @return a list of strings aligned to t
/ @eg .qpipe.transform.exec_benchmark.parent_strings ([] parent_id:`p1`)  ->  ("p1";"")
.qpipe.transform.exec_benchmark.parent_strings:{[t]
    $[not `parent_id in cols t; (count t)#enlist ""; 11h=type t`parent_id; string t`parent_id; t`parent_id]}

/ ---------------------------------------------------------------- the fitted model

/ The fits last read from the snapshot store, and when. The store is a file the fit job writes, so it is read, not remembered, but not on every
/ publication.
.qpipe.transform.exec_benchmark.cache:()
.qpipe.transform.exec_benchmark.cached_at:0Np

/ Every fitted pre-trade cost model in the snapshot store, as a table: its sym, the span fitted on and its id. The coefficients stay in the store
/ (read by id).
/ @return sym, fit_from, fit_to, model_id and recorded (when the snapshot was stored, or last chosen again); one row per snapshot of kind exec_cost_model whose digest holds
/ @eg cols .qpipe.transform.exec_benchmark.stored[]  ->  `sym`fit_from`fit_to`model_id`recorded
.qpipe.transform.exec_benchmark.stored:{[]
    / a process with no status directory has no snapshot store, so no fits - the transform's examples run in one
    if[0=count @[.qetl.status.status_dir;::;{[e] ""}]; :([] sym:`symbol$(); fit_from:`timestamp$(); fit_to:`timestamp$(); model_id:`symbol$(); recorded:`timestamp$())];
    a:.qetl.snapshot.audit[];
    a:update created_at:.qetl.snapshot.chosen_at a from a;
    a:select snapshot_id, content, created_at from a where kind=.qpipe.transform.exec_benchmark.model_kind, digest_ok;
    c:.qetl.snapshot.decode each a`content;
    ([] sym:{x`sym} each c; fit_from:{x`fit_from} each c; fit_to:{x`fit_to} each c; model_id:a`snapshot_id; recorded:a`created_at)}

/ Read the snapshot store now, whatever the cache holds.
/ @return the number of fits stored
/ @eg .qpipe.transform.exec_benchmark.reload[]  ->  0
.qpipe.transform.exec_benchmark.reload:{[]
    `.qpipe.transform.exec_benchmark.cache set .qpipe.transform.exec_benchmark.stored[];
    `.qpipe.transform.exec_benchmark.cached_at set .z.p;
    count .qpipe.transform.exec_benchmark.cache}

/ The fit each fill may use: per fill, the snapshot of its sym with the newest fit_to at or before the given time (pretrade passes the placement); a tie on fit_to (a day
/ fitted again) goes to the one recorded last, then to the larger id, so the choice never depends on the order of the store.
/ @param syms the fills' syms
/ @param times the instants each fill is judged as of: its placement
/ @return a symbol per fill: the model_id, null where the sym has no fit that ended by then
/ @eg .qpipe.transform.exec_benchmark.fit_for[enlist `X;enlist 2026.09.17D10:00:00]  ->  enlist `
.qpipe.transform.exec_benchmark.fit_for:{[syms;times]
    stale:$[null .qpipe.transform.exec_benchmark.cached_at; 1b; (.z.p-.qpipe.transform.exec_benchmark.cached_at)>.qpipe.transform.exec_benchmark.cache_for];
    if[stale; .qpipe.transform.exec_benchmark.reload[]];
    fits:.qpipe.transform.exec_benchmark.cache;
    out:(count syms)#`;
    if[0=count fits; :out];
    ds:distinct syms;
    i:0;
    do[count ds;
        s:ds i;
        rows:where syms=s;
        f:select from fits where sym=s;
        if[count f;
            f:`fit_to`recorded`model_id xasc f;
            j:(f`fit_to) bin times rows;
            out[rows]:?[j>=0;(f`model_id) 0|j;`]];
        i+:1];
    out}

/ The fit each fill's pretrade_cost runs under: the one in force when its order was PLACED. A fit ending between placement and fill was
/ trained on fills after it (hunt 1220 execbench #10). The estimate and the fills twin's guard both ask here.
/ @param t the fills (the library's vocabulary)
/ @return a symbol per fill: the model_id, null where there is none
/ @eg .qpipe.transform.exec_benchmark.fit_of_fills ([] sym:enlist `X; placed_time:enlist 2026.09.17D10:00:00)  ->  enlist `
.qpipe.transform.exec_benchmark.fit_of_fills:{[t] .qpipe.transform.exec_benchmark.fit_for[t`sym;t`placed_time]}

/ The coefficients of a fitted model.
/ @param model_id an exec_cost_model snapshot
/ @return the dictionary bench_pretrade_cost_fit returned
/ @eg .qpipe.transform.exec_benchmark.fitted_of `exec_cost_model_0000000000000000  ->  throws
.qpipe.transform.exec_benchmark.fitted_of:{[model_id] (.qetl.snapshot.content_of model_id)`params}

/ ------------------------------------------------------------------ the values

/ The values of pretrade_cost for some fills: the model of each fill's sym, as of its time, run through the dispatcher on the fills that share it.
/ A fill with no placement time, no fit, or no declared sigma and volume for its sym has none.
/ @param t the fills (the library's vocabulary)
/ @param m the market
/ @return a list of two lists: values (float, null for none) and the snapshot ids (null for none)
/ @private
.qpipe.transform.exec_benchmark.pretrade:{[t;m]
    n:count t;
    v:n#0n;
    ids:n#`;
    picks:.qpipe.transform.exec_benchmark.fit_of_fills t;
    declared:(t`sym) in (key .qpipe.transform.exec_benchmark.sigmas) inter key .qpipe.transform.exec_benchmark.volumes;
    usable:(not null picks) and declared and not null t`placed_time;
    models:distinct picks where usable;
    i:0;
    do[count models;
        id:models i;
        rows:where usable and picks=id;
        sub:t rows;
        c:.qetl.snapshot.content_of id;
        / a fit runs with the sigma and volume it was fitted with, stored beside it, so a later declaration cannot change what one model_id
        / publishes (hunt 1220 execbench #4); a snapshot stored before it carried them runs with the sym's declared ones, as it always did
        stored:all `sigma`volume in key c;
        sig:$[stored; c`sigma; .qf.exec.bench_lookup[key .qpipe.transform.exec_benchmark.sigmas;value .qpipe.transform.exec_benchmark.sigmas;sub`sym]];
        vol:$[stored; c`volume; .qf.exec.bench_lookup[key .qpipe.transform.exec_benchmark.volumes;value .qpipe.transform.exec_benchmark.volumes;sub`sym]];
        p:`params`sigma`volume!(c`params;sig;vol);
        v[rows]:.qf.exec.bench_measure[`pretrade_cost;sub;m;p];
        ids[rows]:(count rows)#id;
        i+:1];
    (v;ids)}

/ One benchmark over the trades: its values, through the dispatcher, and the snapshot each ran under.
/ @param name the benchmark
/ @param t the trades
/ @param m the market
/ @return a list of two lists: values and snapshot ids (null for a benchmark with no fit)
/ @private
.qpipe.transform.exec_benchmark.values:{[name;t;m]
    $[name=`pretrade_cost; .qpipe.transform.exec_benchmark.pretrade[t;m]; (.qf.exec.bench_measure[name;t;m;::];(count t)#`)]}

/ The rows of one benchmark: a row for each trade it has a value for, at the level the trade is and the level it was judged at.
/ @param feed `trade or `fill
/ @param ids the trade ids, strings, aligned to t
/ @param t the trades
/ @param m the market
/ @param name the benchmark
/ @return rows of exec_benchmark, less time
/ @private
.qpipe.transform.exec_benchmark.rows_of:{[feed;ids;t;m;name]
    r:.qpipe.transform.exec_benchmark.values[name;t;m];
    v:r 0;
    ok:not null v;
    k:count where ok;
    judged:.qf.exec.bench_judged_at[name;t];
    pids:.qpipe.transform.exec_benchmark.parent_strings t;
    unit:((.qf.exec.bench_measures) name)`unit;
    ([] trade_time:(t`time) where ok; sym:(t`sym) where ok; venue:(t`venue) where ok; feed:k#feed; trade_id:ids where ok; parent_id:pids where ok;
        level:(t`level) where ok; judged:judged where ok; benchmark:k#name; val:v where ok; unit:k#unit; model_id:(r 1) where ok)}

/ The rows of a set of benchmarks over some trades.
/ @param feed `trade or `fill
/ @param ids the trade ids
/ @param t the trades
/ @param m the market
/ @return rows of exec_benchmark, less time, benchmark by benchmark
/ @private
.qpipe.transform.exec_benchmark.judge:{[feed;ids;t;m]
    if[0=count t; :.qpipe.transform.exec_benchmark.empty[]];
    out:.qpipe.transform.exec_benchmark.rows_of[feed;ids;t;m;] each .qpipe.transform.exec_benchmark.names feed;
    raze out}

/ ------------------------------------------------------------------ the two statistics

/ The benchmarks of public prints, against the books around them.
/ @param trades crypto_public_trades rows (trades_in)
/ @param books market_data rows (books_in): the books before, at and after the prints
/ @return one row per (trade; benchmark) that has a value: rows of exec_benchmark, less time
/ @eg count .qpipe.transform.exec_benchmark.trade_rows[0#.qpipe.transform.exec_benchmark.trades_in;0#.qpipe.transform.exec_benchmark.books_in]  ->  0
.qpipe.transform.exec_benchmark.trade_rows:{[trades;books]
    p:.qpipe.transform.exec_benchmark.trades_of trades;
    m:enlist[`book]!enlist .qpipe.transform.exec_benchmark.book_of books;
    .qpipe.transform.exec_benchmark.judge[`trade;p`ids;p`t;m]}

/ The benchmarks of our fills, against the books around them, at the level the optional tables give each fill.
/ @param exe executions rows (fills_in)
/ @param books market_data rows (books_in)
/ @param fill_orders optional: each fill's order (fill_orders_in); empty for none
/ @param parent_orders optional: the parents of those orders (parent_orders_in); empty for none
/ @return one row per (fill; benchmark) that has a value: rows of exec_benchmark, less time
/ @eg count .qpipe.transform.exec_benchmark.fill_rows[0#.qpipe.transform.exec_benchmark.fills_in;0#.qpipe.transform.exec_benchmark.books_in;0#.qpipe.transform.exec_benchmark.fill_orders_in;0#.qpipe.transform.exec_benchmark.parent_orders_in]  ->  0
.qpipe.transform.exec_benchmark.fill_rows:{[exe;books;fill_orders;parent_orders]
    p:.qpipe.transform.exec_benchmark.fills_of[exe;fill_orders;parent_orders];
    m:enlist[`book]!enlist .qpipe.transform.exec_benchmark.book_of books;
    if[count p`parents; m[`parents]:p`parents];
    .qpipe.transform.exec_benchmark.judge[`fill;p`ids;p`t;m]}

/ The live job's judging of fills: no optional table, since nothing feeds one.
/ @param exe executions rows (fills_in)
/ @param books market_data rows (books_in)
/ @return rows of exec_benchmark, less time
/ @eg count .qpipe.transform.exec_benchmark.fill_rows_live[0#.qpipe.transform.exec_benchmark.fills_in;0#.qpipe.transform.exec_benchmark.books_in]  ->  0
.qpipe.transform.exec_benchmark.fill_rows_live:{[exe;books]
    .qpipe.transform.exec_benchmark.fill_rows[exe;books;0#.qpipe.transform.exec_benchmark.fill_orders_in;0#.qpipe.transform.exec_benchmark.parent_orders_in]}

/ ------------------------------------------------------------ what the twins' sources read

/ The books a window's trades are judged against, read where the market is mapped (the HDB): for each trade's sym, the latest book of each venue at or
/ before the trade and at or before each horizon after it (.qetl.mapped.tob_at) - exactly the instants the benchmarks ask about and no others, so the
/ memory is proportional to the trades and never to the books. A benchmark reads the latest USABLE book at or before an instant: book_of keeps
/ only the books on the venue's clock with both sides quoted, so a venue that withdrew a side, or sent a book without its stamp, is answered by its
/ last usable book, within reach_before. The read takes the same (the `two_sided` match on that clock, limited to reach_before), so these are the
/ books the live job's buffer would have answered with.
/ @param h an open handle to the HDB
/ @param syms the trades' syms
/ @param times the trades' times
/ @param horizons the instants after each trade to read at (timespans; none for a fit)
/ @param extra further probes, a table sym, time (a parent's instants); empty for none
/ @param read_from the oldest book that may be read
/ @return the books, as market_data holds them: source_time, sym, venue, bid, ask, clock
/ @eg count .qpipe.transform.exec_benchmark.books_at[{value x};`symbol$();`timestamp$();`timespan$();0#([] sym:`symbol$(); time:`timestamp$());2026.09.17D00:00:00]  ->  0
.qpipe.transform.exec_benchmark.books_at:{[h;syms;times;horizons;extra;read_from]
    probes:.qetl.mapped.probes[enlist each syms;times;horizons];
    probes:distinct probes,extra;
    .qetl.mapped.read_books_where[h;probes;read_from;1;`all;enlist[`two_sided]!enlist 1b;.qpipe.transform.exec_benchmark.reach_before[];.qpipe.transform.exec_benchmark.clock]}

/ The orders of some fills, where the HDB holds the table: empty when it does not.
/ @param h an open handle to the HDB
/ @param range_from inclusive lower bound of the window
/ @param range_to exclusive upper bound of the window
/ @param ids the fills' ids
/ @return fill_id, parent_id, placed_time, liquidity
/ A fill's order has no column in the window to prune a neighbor by, so the dates are the window's through the stack's calendar and one either
/ side, as the blanket buffer read them, now on the right calendar.
/ @private
.qpipe.transform.exec_benchmark.read_fill_orders:{[h;range_from;range_to;ids]
    r:.qetl.source.ipc_call[h;{[ids;span]
        if[not `fill_orders in tables[]; :0#([] fill_id:(); parent_id:(); placed_time:`timestamp$(); liquidity:`symbol$())];
        r:select fill_id, parent_id, placed_time, liquidity from `fill_orders where date within span, fill_id in ids;
        flip {[c] $[(abs type c) within 20 76h; value c; c]} each flip r
      };(ids;(-1 1)+.qetl.io.partition_span[range_from;range_to])];
    r}

/ The parent orders of some ids, where the HDB holds the table: empty when it does not.
/ @param h an open handle to the HDB
/ @param ids the parents' ids
/ @return the parents, as .qpipe.transform.exec_benchmark.parent_orders_in has them
/ @private
.qpipe.transform.exec_benchmark.read_parent_orders:{[h;ids]
    .qetl.source.ipc_call[h;{[ids]
        if[not `parent_orders in tables[]; :0#([] parent_id:(); sym:`symbol$(); side:`long$(); decision_time:`timestamp$(); start_time:`timestamp$(); end_time:`timestamp$(); total_qty:`float$(); limit_price:`float$())];
        r:select parent_id, sym, side, decision_time, start_time, end_time, total_qty, limit_price from `parent_orders where parent_id in ids;
        flip {[c] $[(abs type c) within 20 76h; value c; c]} each flip r
      };enlist ids]}

/ How far the HDB's books reach, less the furthest instant after a trade a benchmark reads: a window ending at or before this has every book its
/ trades are judged against. A recorder that has landed none gives -0Wp, which means nothing is complete yet.
/ @param h an open handle to the HDB
/ @param market the market whose books count (`crypto), or ` for every market
/ @param after how far after a trade the books are read
/ @return the exclusive instant through which the books the judging needs are present
/ @eg .qpipe.transform.exec_benchmark.books_through[{2026.09.17D10:00:25};`crypto;0D00:00:10]  ->  2026.09.17D10:00:15.000000000
.qpipe.transform.exec_benchmark.books_through:{[h;market;after]
    latest:.qetl.source.ipc_call[h;{[a] .qetl.mapped.newest a};enlist `order`market!(.qetl.mapped.market_order[];market)];
    / max of no rows is -0Wp, and arithmetic on it wraps to a far-future instant
    $[latest<=-0Wp; -0Wp; latest-after]}

/ The rows a feed's example expects: each benchmark called through the dispatcher on trades and a market already in the library's vocabulary, and kept where
/ it has a value. Written beside the assembly it checks and sharing none of it, so an example is held to the library and not to the transform.
/ @param feed `trade or `fill
/ @param names the benchmarks
/ @param ids the trade ids
/ @param t the trades, in the library's vocabulary
/ @param m the market, in the library's vocabulary: a book, and the parents when the trades have them
/ @return rows of exec_benchmark, less time
/ @eg count .qpipe.transform.exec_benchmark.expected_of[`trade;`symbol$();();([] time:`timestamp$(); sym:`symbol$(); venue:`symbol$(); price:`float$(); size:`float$(); side:`long$(); level:`symbol$());(::)]  ->  0
.qpipe.transform.exec_benchmark.expected_of:{[feed;names;ids;t;m]
    pids:.qpipe.transform.exec_benchmark.parent_strings t;
    one:{[feed;ids;pids;t;m;n]
        v:.qf.exec.bench_measure[n;t;m;::];
        ok:not null v;
        k:count where ok;
        ([] trade_time:(t`time) where ok; sym:(t`sym) where ok; venue:(t`venue) where ok; feed:k#feed; trade_id:ids where ok; parent_id:pids where ok;
            level:(t`level) where ok; judged:(.qf.exec.bench_judged_at[n;t]) where ok; benchmark:k#n; val:v where ok; unit:k#((.qf.exec.bench_measures) n)`unit; model_id:k#`)}[feed;ids;pids;t;m];
    raze one each names}

/ The example's books: two venues of sym X at 10:00:00, then one venue's book at each horizon of the reversion after the example's trades
/ (10:00:06, 10:00:15 and 10:01:05).
/ @return market_data rows, the columns the jobs read
/ @private
.qpipe.transform.exec_benchmark.example_books:{[]
    ([] source_time:2026.09.17D10:00:00 2026.09.17D10:00:00 2026.09.17D10:00:06 2026.09.17D10:00:15 2026.09.17D10:01:05;
        sym:5#`X; venue:`V1`V2`V1`V1`V1; bid:99.99 99.98 100.0 100.05 100.1; ask:100.01 100.02 100.02 100.07 100.12; clock:5#`venue)}

/ The example's books in the library's vocabulary, written out here and not assembled by the transform.
/ @return time, sym, venue, mid, bid, ask, bid_size, ask_size
/ @private
.qpipe.transform.exec_benchmark.example_book:{[]
    ([] time:2026.09.17D10:00:00 2026.09.17D10:00:00 2026.09.17D10:00:06 2026.09.17D10:00:15 2026.09.17D10:01:05; sym:5#`X; venue:`V1`V2`V1`V1`V1;
        mid:100.0 100.0 100.01 100.06 100.11; bid:99.99 99.98 100.0 100.05 100.1; ask:100.01 100.02 100.02 100.07 100.12; bid_size:5#0n; ask_size:5#0n)}

/ The example's print: a buy of 2 at 100.02 at 10:00:05 on V1.
/ @private
.qpipe.transform.exec_benchmark.example_trades:{[]
    ([] source_time:enlist 2026.09.17D10:00:05; venue:enlist `V1; sym:enlist `X; side:enlist 1; price:enlist 100.02; size:enlist 2f; trade_id:enlist "t1")}

/ The example's fills: a buy and a sell of 2 on V1 at 10:00:05, on the venue's clock.
/ @private
.qpipe.transform.exec_benchmark.example_fills:{[]
    ([] source_time:2#2026.09.17D10:00:05; venue:2#`V1; sym:2#`X; side:1 -1; size:2#2f; price:100.02 99.99; fill_id:("f1";"f2"); clock:2#`venue)}

/ What the live horizon jobs keep of a batch of either table: trades and fills the judging can use, and the books of the venue's clock.
/ @param x a batch of crypto_public_trades, executions or market_data
/ @return a boolean per row
/ @eg .qpipe.transform.exec_benchmark.keep[([] source_time:enlist 2026.09.17D10:00:00; bid:enlist 1f; ask:enlist 2f; clock:enlist `venue)]  ->  ,1b
.qpipe.transform.exec_benchmark.keep:{[x]
    if[`trade_id in cols x; :(not null x`source_time) and ((x`side) in 1 -1) and .qf.mkt.level_ok["f"$x`price;"f"$x`size]];
    if[`fill_id in cols x; :(not null x`source_time) and ((x`side) in 1 -1) and ((x`clock)=.qpipe.transform.exec_benchmark.clock) and .qf.mkt.level_ok["f"$x`price;"f"$x`size]];
    / a side is a price by level_ok: positive and finite (the flat top of book carries no size)
    (.qf.mkt.level_ok["f"$x`bid;1f]) and (.qf.mkt.level_ok["f"$x`ask;1f]) and (x`clock)=.qpipe.transform.exec_benchmark.clock}

\d .
