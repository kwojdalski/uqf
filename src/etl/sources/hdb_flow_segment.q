/ hdb_flow_segment.q - the markouts a flow segmentation reads, from the local HDB (.qpipe.source.hdb_flow_segment, #3014).
/ .
/ Three inputs, from the one table the segmentation names as its `input` (crypto_trade_markout: the markouts of PUBLIC trades, #3013;
/ crypto_markout, our own fills, has the same long layout and is a second segmentation over another table):
/ .
/ the table's own name  the PRIMARY: the window's markouts, the `total rows, cut on the trade's source_time. The window owns it
/ `fit_markouts  the markouts of the fit_span before the window, which the model is fitted on. Context, never cut to the window
/ `window        the window's own bounds, one row, so the transform can hold the fit to the past and stamp what it assigned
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

/ A markout row is (venue; fill_id; horizon; kind).
.qpipe.source.hdb_flow_segment.row_key:`venue`fill_id`horizon`kind

/ The supporting inputs, as contracts: the fit window's markouts (the same columns), and the window's bounds.
.qpipe.source.hdb_flow_segment.supporting:`fit_markouts`window!(
    ([] source_time:`timestamp$(); venue:`symbol$(); fill_id:(); sym:`symbol$(); side:`long$(); size:`float$(); price:`float$(); horizon:`timespan$(); kind:`symbol$(); move:`float$());
    ([] range_from:`timestamp$(); range_to:`timestamp$()))

/ .u.upd stamps `time` in UTC, and the sources' own stamps are UTC.
.qpipe.source.hdb_flow_segment.tz:`UTC

/ The segmentation's declaration this source reads for.
/ @return the completed spec of the registered segmentation
/ @eg (.qpipe.source.hdb_flow_segment.spec[])`input  ->  `crypto_trade_markout
.qpipe.source.hdb_flow_segment.spec:{[] (.qetl.segment.def .qpipe.source.hdb_flow_segment.segmentation)`spec}

/ The `total markouts of one table, trades whose source_time is in [lo; hi), read from the date partitions a day either side.
/ @param h an open handle to the HDB
/ @param lo inclusive lower bound
/ @param hi exclusive upper bound
/ @return the long markouts, by source_time
/ @eg count .qpipe.source.hdb_flow_segment.read[{[x] 3#.qf.demo.flow_markouts[1;1;2026.09.17D00:00:00]};2026.09.17D00:00:00;2026.09.17D01:00:00]  ->  3
.qpipe.source.hdb_flow_segment.read:{[h;lo;hi]
    tbl:(.qpipe.source.hdb_flow_segment.spec[])`input;
    cs:.qpipe.source.hdb_flow_segment.columns;
    r:.qetl.source.ipc[h;{[tbl;cs;from_ts;to_ts]
        wh:((within;`date;(-1 1)+`date$(from_ts;to_ts));(>=;`source_time;from_ts);(<;`source_time;to_ts);(=;`kind;enlist `total));
        `source_time xasc ?[tbl;wh;0b;cs!cs]}[tbl;cs];lo;hi];  / not a query: its lambda goes through .qetl.source.ipc, which logs it
    r}

/ The window's markouts, the fit window's, and the window's bounds.
/ @param h an open handle to the HDB
/ @param range_from inclusive lower bound
/ @param range_to exclusive upper bound
/ @return the input table's name -> the window's markouts, then fit_markouts and window
/ @eg key .qpipe.source.hdb_flow_segment.fixture[]  ->  `crypto_trade_markout`fit_markouts`window
.qpipe.source.hdb_flow_segment.query:{[h;range_from;range_to]
    span:(.qpipe.source.hdb_flow_segment.spec[])`fit_span;
    ((enlist (.qpipe.source.hdb_flow_segment.spec[])`input),`fit_markouts`window)!(
        .qpipe.source.hdb_flow_segment.read[h;range_from;range_to];
        .qpipe.source.hdb_flow_segment.read[h;range_from-span;range_from];
        ([] range_from:enlist range_from; range_to:enlist range_to))}

/ How far the table's markouts are all there: a trade's rows are written once its furthest horizon has passed, so everything stamped before the
/ newest row's time less the furthest horizon is complete. A table with no rows has nothing complete.
/ @param h an open handle to the HDB
/ @return the exclusive instant through which every trade's markouts are present
/ @eg .qpipe.source.hdb_flow_segment.complete_through[{[x] ([] latest:enlist 2026.09.17D10:00:00; furthest:enlist 0D00:02:00)}]  ->  2026.09.17D09:58:00.000000000
.qpipe.source.hdb_flow_segment.complete_through:{[h]
    tbl:(.qpipe.source.hdb_flow_segment.spec[])`input;
    r:.qetl.source.ipc_call[h;{[tbl]
        ?[tbl;enlist(=;`date;(max;`date));0b;`latest`furthest!((max;`time);(max;`horizon))]};enlist tbl];  / not a query: its lambda goes through .qetl.source.ipc_call, which logs it
    $[(0=count r) or null first r`latest; -0Wp; (first r`latest)-first r`furthest]}

/ Can this window be assigned? One that has trades needs enough history to fit a model on: the same preparation the transform runs, so the gate and
/ the assignment agree. A window with no trades is ready - there is nothing to assign.
/ @param batch the input table's markouts, the fit window's and the window, as the query returns them
/ @param range_from inclusive lower bound
/ @param range_to exclusive upper bound
/ @return the unmet requirements, as a list of strings; () when ready
/ @eg .qpipe.source.hdb_flow_segment.ready[.qpipe.source.hdb_flow_segment.fixture[];2026.09.17D00:00:00;2026.09.18D00:00:00]  ->  ()
.qpipe.source.hdb_flow_segment.ready:{[batch;range_from;range_to] / noqa: QF016 the hook's fixed signature
    if[0=count batch (.qpipe.source.hdb_flow_segment.spec[])`input; :()];
    n:.qetl.segment.fit_size[.qpipe.source.hdb_flow_segment.segmentation;batch`fit_markouts;range_from];
    need:((.qpipe.source.hdb_flow_segment.spec[])`min_fit);
    $[n<need; enlist "the ",string[(.qpipe.source.hdb_flow_segment.spec[])`fit_span]," before the window hold ",string[n]," trades whose markouts were complete by its start, and ",string[need]," are needed to fit"; ()]}

/ Invented flow in three behaviours (informed drift, spike and revert, noise) on the day before the window and in it.
/ @return the input table's name -> the window's markouts, then fit_markouts and window
/ @eg count (.qpipe.source.hdb_flow_segment.fixture[])`crypto_trade_markout  ->  480
.qpipe.source.hdb_flow_segment.fixture:{[]
    cs:.qpipe.source.hdb_flow_segment.columns;
    day:{[cs;per;seed;t0] cs#.qf.demo.flow_markouts[per;seed;t0]}[cs];
    ((enlist (.qpipe.source.hdb_flow_segment.spec[])`input),`fit_markouts`window)!(
        day[40;21;2026.09.17D00:00:00];
        day[40;22;2026.09.16D00:00:00];
        ([] range_from:enlist 2026.09.17D00:00:00; range_to:enlist 2026.09.18D00:00:00))}

.qetl.source.define[.qpipe.source.hdb_flow_segment.source_name;
    `source`table_name`time_column`row_key`columns`types`query`fixture`tz`supporting`complete_through`ready!
    (.qpipe.source.hdb_flow_segment.source_name;(.qpipe.source.hdb_flow_segment.spec[])`input;.qpipe.source.hdb_flow_segment.time_column;.qpipe.source.hdb_flow_segment.row_key;.qpipe.source.hdb_flow_segment.columns;.qpipe.source.hdb_flow_segment.types;.qpipe.source.hdb_flow_segment.query;.qpipe.source.hdb_flow_segment.fixture;.qpipe.source.hdb_flow_segment.tz;.qpipe.source.hdb_flow_segment.supporting;.qpipe.source.hdb_flow_segment.complete_through;.qpipe.source.hdb_flow_segment.ready)];

\d .
