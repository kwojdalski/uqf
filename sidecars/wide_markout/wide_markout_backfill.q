/ wide_markout_backfill.q - markouts of synthetic crypto fills against the HDB's books in their wide layout
/ (.qpipe.job.wide_markout_backfill, #3131).
/ .
/ For each aligned hour the hdb_wide_book source reads the HDB's crypto_book books of the hour and the books around it, and the wide_markout
/ transform (hdb_wide_book.q) widens them to one column per level, places a synthetic fill per (sym, venue) every minute and marks each at
/ -500ms, 1s, 10s and 1m against the level-0 mid, into `wide_book_marks`.
/ .
/ STRICT MODE. With UQF_WIDE_MARKOUT_STRICT=1 in the worker's environment, a window in which ANY markout found no market data (status
/ `unpriced, `stale or `one_sided - a null markout_bps) fails its quality check: it publishes nothing, records no coverage, and the failure
/ names how many markouts, by status, and the first fills and horizons. Without it such rows are published with their status, and the check
/ only refuses rows the transform cannot have made.
/ .
/ Its twin over the nested layout is nested_markout_backfill: the same fills and marks, read without widening, into nested_book_marks.
/ The quality check and the facts are shared, in hdb_wide_book.q.
/ .
/ A WINDOW IS ONE ALIGNED HOUR (align = width): the fill grid is derived from the rows, because a bounded transform is not told its window,
/ so an unaligned run is refused. A window with no book publishes nothing (a bounded worker's rule: an empty primary input runs no transform).
/ `time` is the fill's time.

/ The worker: window = one aligned hour; a rerun of a window replaces its rows.
.qetl.job.bounded.define[`wide_markout_backfill;
    `source`outputs`width`transform`check`facts`procname`note`target_key`window_column`align`on_conflict!
    (`hdb_wide_book;enlist `wide_book_marks;.qpipe.transform.wide_markout.width;`wide_markout;
     .qpipe.transform.wide_markout.quality_check;.qpipe.transform.wide_markout.facts;
     `wide_markout_backfill1;
     "bounded: markouts of synthetic fills against the HDB's crypto_book in its wide layout (one column per level); UQF_WIDE_MARKOUT_STRICT=1 fails a window in which any markout found no market data";
     `sym`venue`fill_time`horizon;`fill_time;.qpipe.transform.wide_markout.width;`replace)];
