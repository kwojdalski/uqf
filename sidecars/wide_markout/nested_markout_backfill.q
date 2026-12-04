/ nested_markout_backfill.q - markouts of synthetic crypto fills against the HDB's books in their nested layout
/ (.qpipe.job.nested_markout_backfill, #3131).
/ .
/ The twin of wide_markout_backfill over the other input layout: the same hdb_wide_book source, the same synthetic fills, horizons, statuses
/ and strict mode (UQF_WIDE_MARKOUT_STRICT), but the nested_markout transform reads each book's level-0 bid and ask as the first item of its
/ bid_prices and ask_prices lists, as crypto_book stores them, without widening. It writes nested_book_marks, which has wide_book_marks'
/ columns; for the same window the two tables must hold the same rows (test_wide_markout.q holds them to it).

/ The worker: window = one aligned hour; a rerun of a window replaces its rows.
.qetl.job.bounded.define[`nested_markout_backfill;
    `source`outputs`width`transform`check`facts`procname`note`target_key`window_column`align`on_conflict!
    (`hdb_wide_book;enlist `nested_book_marks;.qpipe.transform.wide_markout.width;`nested_markout;
     .qpipe.transform.wide_markout.quality_check;.qpipe.transform.wide_markout.facts;
     `nested_markout_backfill1;
     "bounded: markouts of synthetic fills against the HDB's crypto_book in its nested layout (level lists as stored), the twin of wide_markout_backfill; UQF_WIDE_MARKOUT_STRICT=1 fails a window in which any markout found no market data";
     `sym`venue`fill_time`horizon;`fill_time;.qpipe.transform.wide_markout.width;`replace)];
