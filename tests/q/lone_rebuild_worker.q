/ lone_rebuild_worker.q - a rebuild worker run as a real backfill runs it (scripts/processes/torq_backfill.q): a process that loads ONLY that
/ worker, over a real HDB. Not a suite: tests/q/test_normalized_rebuild_real.q starts it, as
/   q tests/q/lone_rebuild_worker.q WORKER ROOT
/ .
/ The day holds the sources' rows, what they make, a row of their own venue they no longer hold, and three XNAS rows of a producer this
/ process has never heard of. It prints lines `out <name> <value>` for the test to read.

\l src/init.q
.qetl.load.only:enlist `$.z.x 0;
\l src/etl/init.q

.qtlone.worker:`$.z.x 0
.qtlone.root:hsym `$.z.x 1
.qtlone.day:2026.10.09
.qtlone.t:2026.10.09D10:00:00
.qetl.io.default:.qetl.io.hdb[.qtlone.root;`time];
.qtlone.table:$[.qtlone.worker=`hdb_executions_rebuild_backfill; `executions; `market_data]

/ rows in the plant's columns, written as one partition of the day
.qtlone.save:{[tn;rows]
    x:$[count rows; (0#.qetl.plant.shape tn) upsert (cols .qetl.plant.shape tn)#rows; 0#.qetl.plant.shape tn];
    if[`sym in cols x; x:`sym`time xasc x];
    (hsym `$(1_string .qtlone.root),"/",(string .qtlone.day),"/",(string tn),"/") set .Q.en[.qtlone.root;x]}

.qtlone.held:{[]
    p:hsym `$(.qetl.io.part_path[.qtlone.root;.qtlone.day;.qtlone.table]),"/";
    .qetl.io.with_domains[.qtlone.root;enlist p;{[p] .qetl.io.desym select from get p};enlist p]}

.qtlone.say:{[name;value_text] -1 "out ",name," ",value_text;}

/ the day replaced by the worker: how it ended, and the rows of each venue then held
.qtlone.run:{[tag]
    ns:.qetl.job.bounded.namespace .qtlone.worker;
    r:@[{[ns] (` sv ns,`init)[`source_version`range_from`range_to!(`v1;`timestamp$.qtlone.day;`timestamp$.qtlone.day+1)]; (` sv ns,`run)[]};ns;{[e] e}];
    .qtlone.say[tag,".state";$[10h=type r; r; string r`state]];
    .qtlone.say[tag,".venues";" " sv string asc exec venue from .qtlone.held[]]}

.qtlone.executions:{[]
    tr:([] time:.qtlone.t+0D00:01*til 2; sym:`EURUSD`GBPUSD; side:1 -1j; price:1.085 1.3; size:1e6 2e6; pip_factor:2#10000j; fill_id:("f1";"f2"));
    .qtlone.save[`trades;tr]; .qtlone.save[`crypto_trades;()]; .qtlone.save[`orders;()];
    live:.qetl.job.stream.normalizer.rows_with_time[`executions;`trades;(0#.qetl.plant.shape `trades) upsert (cols .qetl.plant.shape `trades)#tr];
    / AAA sorts before every sym of the sources: its fx row is met before any new fx row
    stale:update sym:`AAA, fill_id:enlist "stale" from 1#live;
    foreign:update sym:`AAPL, venue:`XNAS, fill_id:("e1";"e2";"e3") from live 0 1 0;
    .qtlone.save[`executions;live,stale,foreign];
    .qtlone.run "first"}

.qtlone.market_data:{[]
    ob:([] time:.qtlone.t+0D00:00:01*til 3; sym:3#`EURUSD; bid_prices:3#enlist 1.1 1.09; bid_sizes:3#enlist 1e6 2e6; ask_prices:3#enlist 1.2 1.21; ask_sizes:3#enlist 1e6 2e6);
    levels:{[lp] ([] time:2#.qtlone.t; ts:2#.qtlone.t; instrument:2#`$"EUR/USD"; venue:2#lp; category:2#`FULL_AMOUNT; settle:2#`SP; side:`bid`ask; lvl:0 0; px:1.0999 1.1001; qty:1e6 1e6)};
    .qtlone.save[`fx_orderbook;ob]; .qtlone.save[`quote;()]; .qtlone.save[`crypto_book;()];
    .qtlone.save[`book_levels;levels[`LPA],levels`LP_NEW];
    live:.qetl.job.stream.normalizer.rows_with_time[`market_data;`fx_orderbook;ob];
    foreign:update sym:`AAPL, venue:`XNAS, market:`equity from live;
    stale:update sym:`AAA from 1#live;
    .qtlone.save[`market_data;live,stale,foreign];
    / LP_NEW is declared by nobody: refused, then the same command after declaring it
    .qtlone.run "first";
    .qetl.venue.ladder_sources,:enlist[`LP_NEW]!enlist `full_amount;
    .qtlone.run "declared"}

.qtlone.go:{[] $[.qtlone.table=`executions; .qtlone.executions[]; .qtlone.market_data[]]}
@[.qtlone.go;::;{[e] .qtlone.say["error";e]}];
exit 0
