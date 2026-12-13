/ hdb_exec_bars_backfill.q - rebuild the fill bars from the HDB (.qpipe.job.hdb_exec_bars_backfill).
/ .
/ The bounded counterpart of the live exec_bars job: for each window, the
/ hdb_executions source reads the HDB's fills, this worker's transform cuts
/ them into the live job's windows (.qetl.job.stream.bars.assign) and
/ aggregates them with the live job's own function
/ (src/etl/transforms/exec_bars.q), and the bars land in the SAME `exec_bar`
/ table. The target key is (sym;bar_start), so writing a window the live job
/ also bars replaces those rows.
/ .
/ A bar is never split across windows, so one that straddled a boundary would be
/ built twice, each time from part of its fills, and the later write would win.
/ The worker declares align (the bar width) and a run whose --from or --to is
/ not a multiple of it is refused (#1303).
/ .
/ The output's own `time` is bar_start+width, the bar's END, so window_column
/ says bar_start: `replace then clears the bars the window produced, not the
/ previous window's last bar, whose end is this window's first instant (#1143;
/ the same class as #972).

\d .

/ Bars for a window of fills with the shared aggregation. Kept: `time`, the
/ bar's end, which the live job leaves for the plant to stamp; a backfill has
/ no receipt time.
/ @param fill_rows rows of the HDB's executions: source_time sym venue fill_id size price
/ @return one row per sym per bar, in exec_bar's columns
/ @eg count .qpipe.job.hdb_exec_bars_backfill.bars .qpipe.source.hdb_executions.fixture[]  ->  3
.qpipe.job.hdb_exec_bars_backfill.bars:{[fill_rows]
    windowed:.qetl.job.stream.bars.assign[.qpipe.transform.exec_bars.width;`source_time;fill_rows];
    b:.qpipe.transform.exec_bars.bars windowed;
    (cols .qetl.plant.shape `exec_bar) xcols update time:bar_start+.qpipe.transform.exec_bars.width from b}

/ A bar has a positive volume, a high no lower than its low, and prices a market
/ trades at - a positive, finite low and high (#3199); anything else means a fill
/ was mis-keyed.
/ @param batch the transformed bars
/ @return no failures, or the offending bars
/ @eg count .qpipe.job.hdb_exec_bars_backfill.quality_check ([] volume:enlist 1f; high:enlist 0w; low:enlist 1.1)  ->  1
.qpipe.job.hdb_exec_bars_backfill.quality_check:{[batch]
    if[0=count batch; :.qetl.job.bounded.no_failures[]];
    bad:select from batch where not (volume>0) and (high>=low) and (low>0) and high<0w;
    $[0=count bad;
      .qetl.job.bounded.no_failures[];
      ([] check:enlist `bar_range; status:enlist `fail;
          detail:enlist string[count bad]," bar(s) with no volume, a high below the low, or a price that is not positive and finite")]}

\d .

/ The same bars as the live transform's example, from fills with no bar_start.
.qetl.transform.define[`hdb_exec_bars;`inputs`output`fn`examples!(
    enlist[`executions]!enlist ([] source_time:`timestamp$(); sym:`symbol$(); venue:`symbol$(); fill_id:(); size:`float$(); price:`float$());
    .qetl.plant.shape `exec_bar;
    .qpipe.job.hdb_exec_bars_backfill.bars;
    enlist `inputs`expected!(
        enlist[`executions]!enlist .qpipe.source.hdb_executions.fixture[];
        ([] time:2026.10.09D10:01:00 2026.10.09D10:02:00 2026.10.09D10:01:00;
            sym:`EURUSD`EURUSD`USDJPY; bar_start:2026.10.09D10:00:00 2026.10.09D10:01:00 2026.10.09D10:00:00;
            open:1.10 1.20 150.0; high:1.12 1.20 150.0; low:1.10 1.20 150.0; close:1.12 1.20 150.0;
            volume:6e6 1e6 5e5; vwap:(6.68%6;1.20;150.0); trades:3 1 1)))];

.qetl.job.bounded.define[`hdb_exec_bars_backfill;
    `source`outputs`width`transform`check`procname`note`target_key`window_column`align`output_reach`twin_of`on_conflict!
    (`hdb_executions;enlist `exec_bar;0D01:00:00;`hdb_exec_bars;
     .qpipe.job.hdb_exec_bars_backfill.quality_check;
     `hdb_exec_bars_backfill1;
     "bounded: rebuilds the fill bars from the HDB's executions with the aggregation exec_bars1 applies live";
     `sym`bar_start;`bar_start;.qpipe.transform.exec_bars.width;.qpipe.transform.exec_bars.width;`exec_bars;`replace)];
