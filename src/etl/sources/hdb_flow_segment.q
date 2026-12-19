/ hdb_flow_segment.q - the markouts a flow segmentation reads, from the local HDB (.qpipe.source.hdb_flow_segment, #3014).
/ .
/ Four inputs, from the one table the segmentation names as its `input` (crypto_trade_markout: the markouts of PUBLIC trades, #3013;
/ crypto_markout, our own fills, has the same long layout and is a second segmentation over another table):
/ .
/ the table's own name  the PRIMARY: the window's markouts, the `total rows, cut on the trade's source_time. The window owns it
/ `fit_markouts  the markouts of the fit_span before the window, which the model is fitted on. Context, never cut to the window
/ `window        the window's own bounds, one row, so the transform can hold the fit to the past and stamp what it assigned
/ `market_book   the books of the market the trades were made into (#3051): the TAPE a segmentation of market-state features reads, from
/                market_data, over each trade's reach before it. Always declared, EMPTY unless the segmentation's features need it
/                (public_trade_curve's do not), so a segmentation that reads no market costs no read of it
/ .
/ A MODEL IS FITTED ON THE PAST ONLY. The fit read stops at the window's start. A trade just before it has markouts that run into the
/ window, and the transform leaves it out of the fit for that (segment_run.q), so the claim does not rest on this query.
/ .
/ A WINDOW IS CLAIMED ONLY WHEN IT CAN BE ASSIGNED. Two hooks keep coverage from claiming one it could not: `complete_through` is how far
/ the table's markouts are all there (a trade's rows land when its furthest horizon has passed), and `ready` holds a window that has trades
/ and too little history to fit on - not published empty, so that coverage never records it as done.
/ .
/ The partitions are read a day either side of the window: the HDB is partitioned on the plant's `time`, which for a markout is its trade's
/ source_time plus the furthest horizon, so a trade near midnight is in the next date's partition.
/ .
/ Live: export UQF_SOURCE_CRED_HDB_FLOW_SEGMENT=localhost:<hdb1's port> in the shell `uqs job backfill` runs from. Without it, the fixture
/ below is used: invented flow, in the three behaviours the segmentation is shown to recover.

\d .

.qpipe.source.hdb_flow_segment.source_name:`hdb_flow_segment

/ The segmentation this source reads for, and so the table it reads.
.qpipe.source.hdb_flow_segment.segmentation:`public_trade_curve

/ The columns of the long layout a segmentation reads.
.qpipe.source.hdb_flow_segment.columns:`source_time`venue`fill_id`sym`side`size`price`horizon`kind`move
.qpipe.source.hdb_flow_segment.types:"psCsjffnsf"

.qpipe.source.hdb_flow_segment.time_column:`source_time

/ A markout row is (venue; sym; fill_id; horizon; kind): a venue's trade id is unique only within a sym on some venues (plant_tables.q).
.qpipe.source.hdb_flow_segment.row_key:`venue`sym`fill_id`horizon`kind

/ The supporting inputs, as contracts: the fit window's markouts (the same columns), and the window's bounds.
.qpipe.source.hdb_flow_segment.supporting:`fit_markouts`window`market_book!(
    ([] source_time:`timestamp$(); venue:`symbol$(); fill_id:(); sym:`symbol$(); side:`long$(); size:`float$(); price:`float$(); horizon:`timespan$(); kind:`symbol$(); move:`float$());
    ([] range_from:`timestamp$(); range_to:`timestamp$());
    .qetl.segment.market.empty_tape[])

/ .u.upd stamps `time` in UTC, and the sources' own stamps are UTC.
.qpipe.source.hdb_flow_segment.tz:`UTC

/ The segmentation's declaration this source reads for.
/ @return the completed spec of the registered segmentation
/ @eg (.qpipe.source.hdb_flow_segment.spec[])`input  ->  `crypto_trade_markout
.qpipe.source.hdb_flow_segment.spec:{[] (.qetl.segment.def .qpipe.source.hdb_flow_segment.segmentation)`spec}

/ What the HDB runs for the `total markouts of one table: trades whose source_time is in [from_ts; to_ts), read from the date partitions a
/ day either side. A lambda over (from_ts; to_ts), so `query` sends it through .qetl.source.ipc, which logs it.
/ @return a projection taking (from_ts; to_ts), returning the long markouts by source_time
/ @eg type .qpipe.source.hdb_flow_segment.markouts[]  ->  104h
.qpipe.source.hdb_flow_segment.markouts:{[]
    tbl:(.qpipe.source.hdb_flow_segment.spec[])`input;
    cs:.qpipe.source.hdb_flow_segment.columns;
    {[tbl;cs;from_ts;to_ts]
        wh:((within;`date;(-1 1)+`date$(from_ts;to_ts));(>=;`source_time;from_ts);(<;`source_time;to_ts);(=;`kind;enlist `total));
        `source_time xasc ?[tbl;wh;0b;cs!cs]}[tbl;cs]}  / not a query: the lambda the HDB runs, which `query` sends through .qetl.source.ipc, which logs it

/ The books of the market the trades of a window were made into: what the segmentation's features of the market's state read, and empty when
/ it has none. One read, where the market is mapped (.qetl.mapped.window_books), for every trade of the window and of the fit window.
/ @param h an open handle to the HDB
/ @param trades the markouts of the trades, with sym, venue and source_time
/ @return the tape: the books of each trade's (instrument; venue) over the reach its features ask for, arranged
/ @eg count .qpipe.source.hdb_flow_segment.books[{value x};0#.qetl.segment.empty_long[]]  ->  0
.qpipe.source.hdb_flow_segment.books:{[h;trades]
    name:.qpipe.source.hdb_flow_segment.segmentation;
    if[(not .qetl.segment.market.needed name) or 0=count trades; :.qetl.segment.market.empty_tape[]];
    .qetl.mapped.arrange[.qetl.segment.market.order[];.qetl.source.ipc_call[h;{[a] .qetl.mapped.window_books a};enlist .qetl.segment.market.read_args[name;trades]]]}

/ The window's markouts, the fit window's, the window's bounds and the market's books.
/ @param h an open handle to the HDB
/ @param range_from inclusive lower bound
/ @param range_to exclusive upper bound
/ @return the input table's name -> the window's markouts, then fit_markouts, window and market_book
/ @eg key .qpipe.source.hdb_flow_segment.fixture[]  ->  `crypto_trade_markout`fit_markouts`window`market_book
.qpipe.source.hdb_flow_segment.query:{[h;range_from;range_to]
    span:(.qpipe.source.hdb_flow_segment.spec[])`fit_span;
    m:.qpipe.source.hdb_flow_segment.markouts[];
    win:.qetl.source.ipc[h;m;range_from;range_to];
    fit:.qetl.source.ipc[h;m;range_from-span;range_from];
    ((enlist (.qpipe.source.hdb_flow_segment.spec[])`input),`fit_markouts`window`market_book)!(
        win;fit;
        ([] range_from:enlist range_from; range_to:enlist range_to);
        .qpipe.source.hdb_flow_segment.books[h;win,fit])}

/ What the HDB runs for complete_through: the date, the newest and the furthest of the newest date partition that holds rows of the table, as
/ one row, or none. Self-contained, because it runs on the HDB. Newest date first, one date at a time, and it stops at the first that holds rows:
/ the old aggregate by date read `time` and `horizon` of EVERY partition to keep the last (#3102).
/ @param tbl the markout table's name
/ @return a table of date, latest, furthest: one row, none when the table has no rows
/ @eg type .qpipe.source.hdb_flow_segment.newest_rows  ->  100h
.qpipe.source.hdb_flow_segment.newest_rows:{[tbl]
    ds:desc distinct @[{.Q.PV};::;()];
    / a table held in memory, not an HDB's: no partitions to walk, the aggregate by date is the whole table
    if[0=count ds;
        d:`date xasc 0!?[tbl;();(enlist `date)!enlist ($;enlist `date;`time);`latest`furthest`n!((max;`time);(max;`horizon);(count;`i))];  / not a query: runs on the HDB inside the lambda complete_through sends through .qetl.source.ipc_call, which logs it
        d:select date, latest, furthest from d where n>0;
        :select from d where i=(count d)-1];
    i:0;
    while[i<count ds;
        r:?[tbl;enlist (=;`date;ds i);0b;`latest`furthest`n!((max;`time);(max;`horizon);(count;`i))];  / not a query: runs on the HDB inside the lambda complete_through sends through .qetl.source.ipc_call, which logs it
        if[0<first r`n; d:ds i; :select date:d, latest, furthest from r];
        i+:1];
    ([] date:`date$(); latest:`timestamp$(); furthest:`timespan$())}

/ How far the table's markouts are all there: a trade's rows are written once its furthest horizon has passed, so everything stamped before the
/ newest row's time less the furthest horizon is complete. Read from the newest partition that holds ROWS of the table: the markout job runs on
/ demand, so the HDB's newest date is often one it did not run on, with an empty partition of the table, and the older partitions' whole curves
/ are still complete. A table with no rows, or whose newest time is infinite, has nothing complete.
/ .
/ No later than .qetl.mapped.held_cap of that partition's date (#3342 TIME3-4): the partitions are by `time`, so a trade whose markouts were
/ written after midnight is in the next date's partition, still in the RDB, however early its source_time.
/ @param h an open handle to the HDB
/ @return the exclusive instant through which every trade's markouts are present
/ @eg .qpipe.source.hdb_flow_segment.complete_through[{[x] ([] date:enlist 2026.09.18; latest:enlist 2026.09.17D10:00:00; furthest:enlist 0D00:02:00)}]  ->  2026.09.17D09:58:00.000000000
.qpipe.source.hdb_flow_segment.complete_through:{[h]
    tbl:(.qpipe.source.hdb_flow_segment.spec[])`input;
    r:.qetl.source.ipc_call[h;.qpipe.source.hdb_flow_segment.newest_rows;enlist tbl];
    newest:first r`latest;
    $[(0=count r) or (null newest) or (newest<=-0Wp) or newest>=0Wp; -0Wp; (newest-first r`furthest)&.qetl.mapped.held_cap first r`date]}

/ Can this window be assigned? One that has trades needs enough history to fit a model on: the same preparation the transform runs, so the gate and
/ the assignment agree. A window with no trades is ready - there is nothing to assign.
/ @param batch the input table's markouts, the fit window's and the window, as the query returns them
/ @param range_from inclusive lower bound
/ @param range_to exclusive upper bound
/ @return the unmet requirements, as a list of strings; () when ready
/ @eg .qpipe.source.hdb_flow_segment.ready[.qpipe.source.hdb_flow_segment.fixture[];2026.09.17D00:00:00;2026.09.18D00:00:00]  ->  ()
.qpipe.source.hdb_flow_segment.ready:{[batch;range_from;range_to] / noqa: QF016 the hook's fixed signature
    if[0=count batch (.qpipe.source.hdb_flow_segment.spec[])`input; :()];
    n:.qetl.segment.fit_size_with[.qpipe.source.hdb_flow_segment.segmentation;batch`fit_markouts;range_from;batch`market_book];
    need:((.qpipe.source.hdb_flow_segment.spec[])`min_fit);
    $[n<need; enlist "the ",string[(.qpipe.source.hdb_flow_segment.spec[])`fit_span]," before the window hold ",string[n]," trades whose markouts were complete by its start, and ",string[need]," are needed to fit"; ()]}

/ Invented flow in three behaviours (informed drift, spike and revert, noise) on the day before the window and in it, and, for a segmentation that
/ reads the market, the invented books around each of its trades (.qf.demo.flow_market).
/ @return the input table's name -> the window's markouts, then fit_markouts, window and market_book
/ @eg count (.qpipe.source.hdb_flow_segment.fixture[])`crypto_trade_markout  ->  480
.qpipe.source.hdb_flow_segment.fixture:{[]
    cs:.qpipe.source.hdb_flow_segment.columns;
    day:{[cs;per;seed;t0] cs#.qf.demo.flow_markouts[per;seed;t0]}[cs];
    win:day[40;21;2026.09.17D00:00:00];
    fit:day[40;22;2026.09.16D00:00:00];
    name:.qpipe.source.hdb_flow_segment.segmentation;
    tape:$[.qetl.segment.market.needed name; .qf.demo.flow_market[win,fit;.qetl.segment.market.reach name;23]; .qetl.segment.market.empty_tape[]];
    ((enlist (.qpipe.source.hdb_flow_segment.spec[])`input),`fit_markouts`window`market_book)!(
        win;fit;
        ([] range_from:enlist 2026.09.17D00:00:00; range_to:enlist 2026.09.18D00:00:00);
        tape)}

.qetl.source.define[.qpipe.source.hdb_flow_segment.source_name;
    `source`table_name`time_column`row_key`columns`types`query`fixture`tz`supporting`complete_through`ready`read_margin!
    (.qpipe.source.hdb_flow_segment.source_name;(.qpipe.source.hdb_flow_segment.spec[])`input;.qpipe.source.hdb_flow_segment.time_column;.qpipe.source.hdb_flow_segment.row_key;.qpipe.source.hdb_flow_segment.columns;.qpipe.source.hdb_flow_segment.types;.qpipe.source.hdb_flow_segment.query;.qpipe.source.hdb_flow_segment.fixture;.qpipe.source.hdb_flow_segment.tz;.qpipe.source.hdb_flow_segment.supporting;.qpipe.source.hdb_flow_segment.complete_through;.qpipe.source.hdb_flow_segment.ready;{[] ((.qpipe.source.hdb_flow_segment.spec[])`fit_span)+.qetl.segment.market.reach .qpipe.source.hdb_flow_segment.segmentation})];

\d .
