/ hdb_vol_measure_backfill.q - the volatility measures of the book feed, re-derived from the HDB (.qpipe.job.hdb_vol_measure_backfill, #3064).
/ .
/ The bounded twin of vol_measure1. For each aligned hour the hdb_vol_book source reads the HDB's market_data books of the hour and of the hour
/ before it, and the transform runs them through the rolling kind's own cut (.qetl.job.stream.rolling.series) with the live job's one statistic
/ (.qpipe.transform.vol_measure.book_stats) at every grid point of the hour, into the SAME `vol_measure` table. A twin of the trade feed is
/ hdb_vol_measure_trades_backfill: the two jobs write one table, so each twin is a PARTITION of it (partition `book, partition_column `feed) and
/ its `replace clears only the rows of its own feed.
/ .
/ WHAT IT SHARES, AND SO CANNOT DRIFT FROM: the statistic, the measure set, the window lengths, the half-open (as_of-N, as_of] cut and the
/ period grid, the fits (read by as_of from the snapshot store, as the live job reads them). tests/q/test_vol_measure.q runs the live job
/ and this worker over one hour of books and requires the same rows.
/ .
/ A WINDOW IS ONE ALIGNED HOUR (align = width): the grid is derived from the rows, because a bounded transform is not told its window, so an
/ unaligned run is refused. Grid points are every period from the hour's start, as the live job's are.
/ .
/ WHERE IT DIFFERS FROM THE LIVE JOB, on purpose.
/ .  A window with NO book in it publishes nothing (a bounded worker's rule: an empty primary input runs no transform), where the live job
/    keeps publishing for a key that was active in the previous hour.
/ .  No window length is withheld for want of coverage - the source reads the whole lookback, which a live job restarted at midnight does not have.
/    Lateness and the receipt cut ARE shared: the source reads each book's plant `time`, and the rolling kind's series drops a book received later
/    than the lateness after its stamp and leaves a book out of the grid points before its receipt, as the live job does.
/ .  `time` is as_of, where the live job's is the plant's stamp a moment later.
/ .  The fits are those stored when it runs: a model measure is as complete as the snapshot store was.

\d .

/ How long a window is: one aligned hour, and the live jobs' grid (src/etl/transforms/vol_measure.q).
.qpipe.job.hdb_vol_measure_backfill.width:.qpipe.transform.vol_measure.width

/ The series for one window: the live job's statistic at every grid point of it, from the window's books and the books before it.
/ @param books the window's books
/ @param before the books before the window (context; any at or after its start are ignored)
/ @return rows in vol_measure's columns, `time` the grid point
.qpipe.job.hdb_vol_measure_backfill.series:{[books;before]
    ws:.qpipe.transform.vol_measure.window_start[books`source_time];
    rows:(select from before where source_time<ws),books;
    out:.qetl.job.stream.rolling.series[`vol_measure;rows;.qpipe.transform.vol_measure.grid[ws]];
    (cols .qetl.plant.shape `vol_measure) xcols update time:as_of from out}

/ The rows are the feed's, a value is a number, and a fitted measure names the snapshot it ran under.
/ @param batch the transformed rows
/ @return no failures, or the offending rows
.qpipe.job.hdb_vol_measure_backfill.quality_check:{[batch]
    if[0=count batch; :.qetl.job.bounded.no_failures[]];
    bad:(count select from batch where not feed=`book)+(count select from batch where null val)+count select from batch where (not null model_id) and null .qpipe.transform.vol_measure.field[`fit;measure];
    $[0=bad;
      .qetl.job.bounded.no_failures[];
      ([] check:enlist `consistent_rows; status:enlist `fail; detail:enlist string[bad]," row(s) a book twin cannot have made")]}

/ What a run records about its window.
/ @param batch the transformed rows
/ @return the grid points published, syms, and measures
.qpipe.job.hdb_vol_measure_backfill.facts:{[batch]
    if[0=count batch; :(enlist `span)!enlist "empty window"];
    `as_ofs`syms`measures!(count distinct batch`as_of;count distinct batch`sym;count distinct batch`measure)}

/ The example's rows: the live statistic applied at every grid point of the fixture's hour to the books in (as_of - 1h, as_of], each offered to
/ every window length with its `inside` worked from the definition (a book is in the window ending at as_of when its stamp is after
/ as_of less the window and not after as_of) - the cut written out here, not called, so the twin's series is held to it. Two grid points
/ whose windows hold the same books have the same values, so the statistic runs once per distinct set of books (the rows that are inside each
/ window length) and the rows of the others are copies under their own as_of.
/ @return rows in vol_measure's columns, `time` the grid point
/ @private
.qpipe.job.hdb_vol_measure_backfill.example_expected:{[]
    f:.qpipe.source.hdb_vol_book.fixture[];
    all_books:(f`books_before),f`market_data;
    ws:.qpipe.transform.vol_measure.window_start (f`market_data)`source_time;
    reach:last .qpipe.transform.vol_measure.windows;
    wins:.qpipe.transform.vol_measure.windows;
    tagged:{[all_books;reach;wins;a]
        live:select from all_books where source_time>a-reach, source_time<=a;
        raze {[live;a;w] update window:w, as_of:a, inside:source_time>a-w from live}[live;a] each wins}[all_books;reach;wins] each .qpipe.transform.vol_measure.grid ws;
    sigs:{[t] -8!select window, source_time, inside from t where inside} each tagged;
    u:distinct sigs;
    idx:u?sigs;
    computed:{[t] $[count t; .qpipe.transform.vol_measure.book_stats t; ()]} each tagged idx?til count u;
    out:raze {[computed;i;t] r:computed i; $[count r; update time:first t`as_of, as_of:first t`as_of from r; ()]}[computed]'[idx;tagged];
    (cols .qetl.plant.shape `vol_measure) xcols out}

\d .

/ The worker: window = one aligned hour, and a `replace of the feed's rows in it: a book feed refiled under a corrected venue or sym leaves none of
/ the old one's rows. spare_unread: a row it cannot make again - of a venue it read no book of, of a measure it has no fit for, in an hour whose
/ look-back is gone - stays, with a warning.
.qetl.transform.define[`hdb_vol_measure;`inputs`output`fn`examples!(
    `market_data`books_before!(2#enlist .qetl.plant.columns[`market_data;.qpipe.source.hdb_vol_book.columns]);
    .qetl.plant.shape `vol_measure;
    {[market_data;books_before] .qpipe.job.hdb_vol_measure_backfill.series[market_data;books_before]};
    enlist `inputs`expected!(
        .qpipe.source.hdb_vol_book.fixture[];
        .qpipe.job.hdb_vol_measure_backfill.example_expected[]))];

.qetl.job.bounded.define[`hdb_vol_measure_backfill;
    `source`outputs`width`transform`check`facts`procname`note`target_key`window_column`align`on_conflict`spare_unread`twin_of`partition`partition_column!
    (`hdb_vol_book;enlist `vol_measure;.qpipe.job.hdb_vol_measure_backfill.width;`hdb_vol_measure;
     .qpipe.job.hdb_vol_measure_backfill.quality_check;.qpipe.job.hdb_vol_measure_backfill.facts;
     `hdb_vol_measure_backfill1;
     "bounded: re-derives the volatility measures of the books from the HDB's market_data with the statistic vol_measure1 applies live";
     `sym`venue`window`as_of`measure;`as_of;.qpipe.job.hdb_vol_measure_backfill.width;`replace;`sym`venue`measure;`vol_measure;`book;`feed)];
