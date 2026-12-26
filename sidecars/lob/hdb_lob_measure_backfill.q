/ hdb_lob_measure_backfill.q - the order-book features, re-derived from the HDB (.qpipe.job.hdb_lob_measure_backfill, #3125).
/ .
/ The bounded twin of lob_measure1. For each aligned hour the hdb_lob_book source reads the HDB's market_data books of the hour and the history before
/ it (the live job's history_span: its longest window plus its look-back, which is where the opening book of the first windows is), and the
/ transform runs them through the rolling kind's own cut (.qetl.job.stream.rolling.series) with the live job's one statistic
/ (.qpipe.transform.lob_measure.book_stats) at every grid point of the hour, into the SAME `lob_measure` table.
/ .
/ WHAT IT SHARES, AND SO CANNOT DRIFT FROM: the statistic, the spec set, the window lengths, the cadence of each (the hour only on the 5 minute
/ points), the half-open (as_of-N, as_of] cut, the look-back and the period grid. tests/q/test_lob_measure.q runs the live job and this worker over
/ one hour of books and requires the same rows.
/ .
/ A WINDOW IS ONE ALIGNED HOUR (align = width): the grid is derived from the rows, because a bounded transform is not told its window, so an
/ unaligned run is refused.
/ .
/ WHERE IT DIFFERS FROM THE LIVE JOB, on purpose.
/ .  A window with NO book in it is offered the book in force when it opens, if it is within max_age of the start (hdb_lob_book.in_force), so the
/    hour-start rows are published as the live job does; with no such book it publishes nothing (a bounded worker's rule: an empty primary input
/    runs no transform), where the live job keeps publishing for a key that was active in the previous hour.
/ .  No window length is withheld for want of coverage - the source reads the whole history, which a live job restarted at midnight does not have.
/    Lateness and the receipt cut ARE shared: the source reads each book's plant `time`, and the rolling kind's series drops a book received later than
/    the lateness after its stamp and leaves a book out of the grid points before its receipt, as the live job does.
/ .  A source whose ladder kind nobody declared REFUSES the window by name, where the live job drops its books and publishes the others: a window
/    with that source's rows missing would be claimed covered, and the same command after the declaration would make nothing. Declare it, run again.
/ .  `time` is as_of, where the live job's is the plant's stamp a moment later.

\d .

/ How long a window is: one aligned hour, and the live job's grid (hdb_lob_book.q).
.qpipe.job.hdb_lob_measure_backfill.width:.qpipe.transform.lob_measure.width

/ The series for one window: the live job's statistic at every grid point of it, from the window's books and the books before it.
/ @param books the window's books
/ @param before the books before the window (context; any at or after its start are ignored)
/ @return rows in lob_measure's columns, `time` the grid point
/ @throws error naming a source, in the window or its history, whose ladder kind nobody declared (.qetl.venue.ladder_sources)
.qpipe.job.hdb_lob_measure_backfill.series:{[books;before]
    / refused here, before book_stats drops them: coverage has no way to say "all but this source"
    .qetl.venue.ladder_of[(books`market),before`market;(books`venue),before`venue];
    / books all in `before` are the book in force at the window's start, offered for a window with none of its own (hdb_lob_book.in_force): its hour
    / is the one that starts within max_age of it
    carried:(0<count books) and all (flip books`sym`venue`source_time) in flip before`sym`venue`source_time;
    ws:.qpipe.transform.lob_measure.window_start[$[carried; .qpipe.transform.lob_measure.max_age+books`source_time; books`source_time]];
    rows:(select from before where source_time<ws),$[carried; 0#books; books];
    out:.qetl.job.stream.rolling.series[`lob_measure;rows;.qpipe.transform.lob_measure.grid[ws]];
    (cols .qetl.plant.shape `lob_measure) xcols update time:as_of from out}

/ A value is a number, and the support it came with is a share of the window and some books.
/ @param batch the transformed rows
/ @return no failures, or the offending rows
.qpipe.job.hdb_lob_measure_backfill.quality_check:{[batch]
    if[0=count batch; :.qetl.job.bounded.no_failures[]];
    bad:count select from batch where (null val) or (null cover) or (cover<0f) or (cover>1f) or n_books<1;
    $[0=bad;
      .qetl.job.bounded.no_failures[];
      ([] check:enlist `consistent_rows; status:enlist `fail; detail:enlist string[bad]," row(s) a book twin cannot have made")]}

/ What a run records about its window.
/ @param batch the transformed rows
/ @return the grid points published, syms, and measures
.qpipe.job.hdb_lob_measure_backfill.facts:{[batch]
    if[0=count batch; :(enlist `span)!enlist "empty window"];
    `as_ofs`syms`measures!(count distinct batch`as_of;count distinct batch`sym;count distinct batch`measure)}

/ The example's input: one book at the hour's last grid point, so the series is empty at every other grid point (nothing is offered before the first
/ book) and is the live statistic at that one.
/ @return `market_data`books_before!(the book; none)
/ @private
.qpipe.job.hdb_lob_measure_backfill.example_inputs:{[]
    b:update time:source_time from .qpipe.transform.lob_measure.books[2026.09.17D10:59:30;0D00:00:05;1;`X;`UQFDEPTH];
    `market_data`books_before!(b;0#b)}

/ The example's rows: the live statistic at the grid point the book is at, on the books offered there, worked from the definition of the cut.
/ @return rows in lob_measure's columns, `time` the grid point
/ @private
.qpipe.job.hdb_lob_measure_backfill.example_expected:{[]
    i:.qpipe.job.hdb_lob_measure_backfill.example_inputs[];
    a:first (i`market_data)`source_time;
    out:.qpipe.transform.lob_measure.book_stats .qpipe.transform.lob_measure.offered[i`market_data;a];
    (cols .qetl.plant.shape `lob_measure) xcols update time:as_of from out}

\d .

/ The worker: window = one aligned hour; the key upserts over what the live job published. Not `replace: an hour with no book of its own runs no
/ transform, and a replace clears the window even for an empty result - the live job's rows for a quiet hour (its 1h windows keep running after the
/ last book) would go and none be written, and the run would claim the hour covered. The cost, as in the live job's other twins: a row the
/ re-derivation no longer makes is NOT cleared by a rerun; `uqs job backfill --on-conflict replace` clears the window for one run, when that is wanted.
.qetl.transform.define[`hdb_lob_measure;`inputs`output`fn`examples!(
    `market_data`books_before!(2#enlist .qetl.plant.columns[`market_data;.qpipe.source.hdb_lob_book.columns]);
    .qetl.plant.shape `lob_measure;
    {[market_data;books_before] .qpipe.job.hdb_lob_measure_backfill.series[market_data;books_before]};
    enlist `inputs`expected!(
        .qpipe.job.hdb_lob_measure_backfill.example_inputs[];
        .qpipe.job.hdb_lob_measure_backfill.example_expected[]))];

.qetl.job.bounded.define[`hdb_lob_measure_backfill;
    `source`outputs`width`transform`check`facts`procname`note`target_key`window_column`align`on_conflict`twin_of!
    (`hdb_lob_book;enlist `lob_measure;.qpipe.job.hdb_lob_measure_backfill.width;`hdb_lob_measure;
     .qpipe.job.hdb_lob_measure_backfill.quality_check;.qpipe.job.hdb_lob_measure_backfill.facts;
     `hdb_lob_measure_backfill1;
     "bounded: re-derives the order-book features of the books from the HDB's market_data with the statistic lob_measure1 applies live";
     `sym`venue`window`as_of`measure`variant`agg;`as_of;.qpipe.job.hdb_lob_measure_backfill.width;`upsert;`lob_measure)];
