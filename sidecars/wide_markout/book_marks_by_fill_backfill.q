/ book_marks_by_fill_backfill.q - the synthetic-fill markouts, one row per fill (.qpipe.job.book_marks_by_fill_backfill, #3131).
/ .
/ wide_markout_backfill's markouts in the other output layout: where wide_book_marks has a row per fill and horizon, book_marks_by_fill has
/ a row per fill, with ref_time_<h>, ref_mid_<h>, markout_<h> (bps) and status_<h> for each horizon h in
/ milliseconds: neg_500 (before the fill), 1000, 10000 and 60000. The same source,
/ the same wide read of the books and the same scoring, then pivoted (.qpipe.transform.wide_markout.by_fill), so its values are
/ wide_book_marks' for the same window. Strict mode (UQF_WIDE_MARKOUT_STRICT=1) fails a window in which any fill's horizon found no market
/ data, as for the other two jobs.

/ The worker: window = one aligned hour; a rerun of a window replaces its rows.
.qetl.job.bounded.define[`book_marks_by_fill_backfill;
    `source`outputs`width`transform`check`facts`procname`note`target_key`window_column`align`on_conflict!
    (`hdb_wide_book;enlist `book_marks_by_fill;.qpipe.transform.wide_markout.width;`book_marks_by_fill;
     .qpipe.transform.wide_markout.by_fill_quality_check;
     {[batch] $[0=count batch; (enlist `window)!enlist "empty window"; `fills`fully_marked!(count batch;sum all `ok=batch `$"status_",/:.qpipe.transform.wide_markout.labels[])]};
     `book_marks_by_fill_backfill1;
     "bounded: wide_markout_backfill's markouts of synthetic fills against the HDB's crypto_book, one row per fill with each horizon's columns; UQF_WIDE_MARKOUT_STRICT=1 fails a window in which any markout found no market data";
     `sym`venue`fill_time;`fill_time;.qpipe.transform.wide_markout.width;`replace)];
